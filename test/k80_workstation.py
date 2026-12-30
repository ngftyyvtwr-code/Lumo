"""Short-lived workstation for the isolated Lumo QA build. Synthetic data only."""
import argparse
import base64
import datetime as dt
import hmac
import http.client
import http.server
import ipaddress
import json
import os
from pathlib import Path
import re
import secrets
import socket
import ssl
import subprocess
import tempfile
import threading
import time
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.pbkdf2 import PBKDF2HMAC
from cryptography.x509.oid import NameOID

PKG = 'com.pocketagent.pocket_agent.debug'
HOST = '192.168.137.1'
PROMPT = 'What is 8 + 7? Respond with only the number.'
PREFIX = 'lumo-capsule-v1:'
AAD = b'LUMO-CAPSULE-v1'
MODEL = 'phi3:mini'
ADB = os.environ.get('ADB') or 'adb'


def compact(obj):
    return json.dumps(obj, ensure_ascii=False, separators=(',', ':')).encode('utf-8')


def url64(raw):
    return base64.urlsafe_b64encode(raw).rstrip(b'=')


def decode64(raw):
    return base64.b64decode(raw + b'=' * (-len(raw) % 4), altchars=b'-_', validate=True)


def cipher(password, salt):
    key = PBKDF2HMAC(algorithm=hashes.SHA256(), length=32, salt=salt,
                     iterations=210000).derive(password.encode('utf-8'))
    return AESGCM(key)


def seal(password, state):
    envelope = compact({'version': 1, 'createdAt': int(time.time()*1000), 'state': state})
    salt, iv = os.urandom(16), os.urandom(12)
    data = cipher(password, salt).encrypt(iv, envelope, AAD)
    inner = b'.'.join(map(url64, (salt, iv, data)))
    return PREFIX + base64.urlsafe_b64encode(inner).decode('ascii')


def restore(password, capsule):
    if not capsule.startswith(PREFIX) or len(capsule) > 524288:
        raise ValueError('format')
    salt, iv, payload = map(decode64, decode64(capsule[len(PREFIX):].encode('ascii')).split(b'.'))
    if len(salt) != 16 or len(iv) != 12 or len(payload) > 262160:
        raise ValueError('sizes')
    env = json.loads(cipher(password, salt).decrypt(iv, payload, AAD))
    if env['version'] != 1:
        raise ValueError('version')
    return env['state']


def tls(addr):
    key = ec.generate_private_key(ec.SECP256R1())
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, 'Lumo temporary test')])
    now = dt.datetime.now(dt.timezone.utc)
    cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name)
        .public_key(key.public_key()).serial_number(x509.random_serial_number())
        .not_valid_before(now - dt.timedelta(minutes=10)).not_valid_after(now + dt.timedelta(minutes=20))
        .add_extension(x509.BasicConstraints(ca=True, path_length=0), critical=True)
        .add_extension(x509.SubjectAlternativeName([x509.IPAddress(ipaddress.ip_address(addr))]), critical=False)
        .sign(key, hashes.SHA256()))
    public = cert.public_bytes(serialization.Encoding.PEM)
    server = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    server.minimum_version = ssl.TLSVersion.TLSv1_2
    with tempfile.TemporaryDirectory(prefix='LumoLocalTLS_') as folder:
        file = Path(folder) / 'ephemeral.pem'
        file.write_bytes(public + key.private_bytes(serialization.Encoding.PEM,
            serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
        server.load_cert_chain(str(file))
    return public.decode(), server


def local_model(body=None):
    api = http.client.HTTPConnection('127.0.0.1', 19673, timeout=105)
    try:
        if body is None:
            api.request('GET', '/v1/models')
        else:
            api.request('POST', '/v1/chat/completions', compact(body),
                        {'Content-Type':'application/json', 'Accept':'text/event-stream'})
        resp = api.getresponse()
        if resp.status != 200:
            raise RuntimeError('local model HTTP %s' % resp.status)
        raw = resp.read(1048576)
        if body is None and MODEL not in {m['id'] for m in json.loads(raw)['data']}:
            raise ValueError('expected local model unavailable')
        if body is not None and b'[DONE]' not in raw:
            raise ValueError('incomplete local answer')
        return raw
    finally:
        api.close()


class Endpoint(http.server.ThreadingHTTPServer):
    def verify_request(self, request, client_address):
        return client_address[0] == self.peer

    def get_request(self):
        conn, addr = self.socket.accept()
        if addr[0] != self.peer:
            conn.close()
            raise ConnectionAbortedError()
        conn.settimeout(8)
        return self.tls_ctx.wrap_socket(conn, server_side=True), addr

    def handle_error(self, request, client_address):
        print('transport interrupted', flush=True)


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def answer(self, code, data=b'{}', mime='application/json'):
        self.send_response(code)
        self.send_header('Content-Type', mime)
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def allowed(self):
        if not hmac.compare_digest(self.headers.get('Authorization',''), 'Bearer ' + self.server.token):
            print('015 missing authorization rejected HTTP 401', flush=True)
            self.answer(401)
            return False
        return True

    def do_GET(self):
        if not self.allowed():
            return
        if self.path != '/v1/models':
            return self.answer(404)
        local_model()
        print('015 authenticated catalog, peer verified', flush=True)
        self.answer(200, compact({'data':[{'id':MODEL}]}))

    def do_POST(self):
        if not self.allowed():
            return
        if self.path != '/v1/chat/completions':
            return self.answer(404)
        try:
            n = int(self.headers.get('Content-Length',0))
            if not 0 < n <= 4096:
                return self.answer(413)
            request = json.loads(self.rfile.read(n))
            if request.get('messages') != [{'role':'user','content':PROMPT}] or request.get('stream') is not True:
                return self.answer(400)
            if request.get('model') == 'qa-offline':
                print('014 injected unavailable primary HTTP 503', flush=True)
                return self.answer(503)
            if request.get('model') != MODEL:
                return self.answer(400)
            with self.server.lock:
                self.server.rounds += 1
                i = self.server.rounds
            if i == 1:
                print('015 forcing single TLS connection close before response', flush=True)
                self.close_connection = True
                self.connection.shutdown(socket.SHUT_RDWR)
                self.connection.close()
                return
            if i > 3:
                return self.answer(429)
            # A fixed, locally generated request. No arbitrary request is proxied.
            start = time.monotonic()
            raw = local_model({'model': MODEL, 'messages':[{'role':'user','content':PROMPT}],
                'stream':True, 'temperature':0, 'max_tokens':16})
            self.answer(200, raw, 'text/event-stream')
            print(f'015 local inference {i-1}/2 complete seconds={time.monotonic()-start:.2f}', flush=True)
            if i == 3:
                self.server.done.set()
        except Exception as err:
            print('local inference failure', type(err).__name__, flush=True)
            self.answer(502)


def run():
    parser = argparse.ArgumentParser()
    parser.add_argument('mode',choices=['lan','usb','capsule','selftest'])
    parser.add_argument('--serial')
    args=parser.parse_args()
    if args.mode != 'selftest' and not args.serial:
        raise ValueError('explicit QA device required')

    def adb(*cmd, data=None, checked=True):
        r = subprocess.run([ADB, '-s', args.serial, *cmd], input=data, capture_output=True, timeout=12)
        if checked and r.returncode:
            raise RuntimeError('USB operation failed')
        return r.stdout

    def private(line, **kwargs):
        return adb('shell','-T','run-as '+PKG+' '+line,**kwargs)

    run_id = secrets.token_hex(6)
    password='QA-迁移-'+secrets.token_hex(12)
    state={'plans':[{'title':'合成迁移 '+run_id,'details':'测试内容，不含个人信息','nextStep':'本机核对','status':'paused'}],
           'appearance':{'themeMode':'dark','fontScale':1.15}}
    request={'run':run_id, 'password':password, 'capsule':seal(password,state)}
    if restore(password,request['capsule']) != state:
        raise RuntimeError('PC capsule roundtrip')
    print('029 PC reference round trip PASS', flush=True)
    server=None
    reverse_port=None
    if args.mode != 'selftest':
        if private('id -u').strip().isdigit() is False:
            raise RuntimeError('debug package not accessible')
    if args.mode!='capsule':
        peer=addr='127.0.0.1'
        if args.mode=='lan':
            addr=HOST
            match=re.search(rb'dev wlan\d+ .*src (192\.168\.137\.\d+)',adb('shell','ip','route','get',HOST))
            if not match:
                raise RuntimeError('K80 has no direct WLAN route to the PC hotspot')
            peer=match.group(1).decode()
        local_model()
        cert,ctx=tls(addr)
        port_override = int(os.environ.get('LUMO_QA_PORT','0')) if args.mode=='lan' else 0
        if port_override and not 1024 <= port_override <= 65535:
            raise ValueError('bad test port')
        server=Endpoint((addr,port_override),Handler)
        server.tls_ctx=ctx
        server.peer=peer
        server.rounds=0
        server.done=threading.Event()
        server.lock=threading.Lock()
        server.token=secrets.token_urlsafe(32)
        threading.Thread(target=server.serve_forever,daemon=True).start()
        port=server.server_port
        if args.mode=='usb':
            reverse_port=int(adb('reverse','tcp:0',f'tcp:{port}').strip())
            port=reverse_port
        request.update(base=f'https://{addr}:{port}/v1',cert=cert,token=server.token)
    try:
        if args.mode=='selftest':
            tls_ctx=ssl.create_default_context(cadata=cert)
            def send(method,route,body=None,token=server.token):
                c=http.client.HTTPSConnection(addr,port,context=tls_ctx,timeout=115)
                try:
                    c.request(method,route,body,{'Authorization':'Bearer '+token})
                    r=c.getresponse()
                    return r.status,r.read()
                finally:
                    c.close()
            assert send('GET','/v1/models',token='invalid')[0]==401
            assert send('GET','/v1/models')[0]==200
            data={'model':MODEL,'messages':[{'role':'user','content':PROMPT}],'stream':True}
            try:
                send('POST','/v1/chat/completions',compact(data))
                raise RuntimeError('expected a disconnected stream')
            except http.client.RemoteDisconnected:
                pass
            for i in [0,1]:
                if i==1:
                    assert send('POST','/v1/chat/completions',compact({**data,'model':'qa-offline'}))[0]==503
                code,raw=send('POST','/v1/chat/completions',compact(data))
                text=''.join((json.loads(line[6:])['choices'][0]['delta'].get('content') or '')
                    for line in raw.splitlines() if line.startswith(b'data: {'))
                assert code==200 and re.search(r'\b15\b',text)
            print('PC self-test HTTP and inference PASS',flush=True)
            return
        private("sh -c 'umask 077; cat > cache/lumo1229_in.json'",data=compact(request))
        print('READY K80 fixture staged mode='+args.mode,flush=True)
        deadline=time.monotonic()+260
        while time.monotonic()<deadline:
            raw=private('cat cache/lumo1229_out.json',checked=False)
            if raw and raw.startswith(b'{') and len(raw)<=32768:
                out=json.loads(raw)
                if out['run']==run_id:
                    received=restore(password,out['capsule'])
                    state['plans'][0]['status']='done'
                    if received!=state:
                        raise RuntimeError('PC migration verification failed')
                    print('029 Android_to_PC PASS all portable fields + paused to done',flush=True)
                    break
            time.sleep(1)
        else:
            raise TimeoutError('mobile QA did not return the encrypted fixture')
        if server:
            if not server.done.wait(timeout=190):
                raise TimeoutError('mobile workstation test did not complete')
            print('015 peer and auth + interrupted request + local inference complete mode='+args.mode,flush=True)
    finally:
        if server is not None:
            server.shutdown()
            server.server_close()
        if args.mode!='selftest':
            for suffix in ('in','out','tmp'):
                private('unlink cache/lumo1229_'+suffix+'.json',checked=False)
        if reverse_port is not None:
            adb('reverse','--remove','tcp:'+str(reverse_port),checked=False)
        print('Temporary test endpoint closed',flush=True)


if __name__=='__main__':
    run()

