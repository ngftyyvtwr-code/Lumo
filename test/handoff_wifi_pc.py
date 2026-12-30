"""Send a synthetic two-step checkpoint to tool/handoff_wifi_check.dart."""
import argparse
import base64
import hashlib
import hmac
import ipaddress
import json
import re
import secrets
import socket
import subprocess
import time

from k80_workstation import compact, seal, restore, url64, HOST, PKG


def sha(data):
    return hashlib.sha256(data).hexdigest()


def make_checkpoint(source, target, key):
    now = int(time.time() * 1000)
    messages = [
        dict(id=i, role=role, content=text, reasoning='', images=[], time='2026-12-30T00:00:00.000Z')
        for i, role, text in [
            ('question', 'user', '帮我按优先级整理本周的任务。'),
            ('step1', 'assistant', '已核对本周计划，找到两项未完成的任务。'),
            ('step2', 'assistant', '按截止时间排序，周报初稿排在前面。'),
            ('answer', 'assistant', '本周还有 **2 项待办**。建议先写周报，再核对交付清单。\n\n1. **周三前**  完成项目周报初稿。\n2. **周五前**  核对下周的交付清单。'),
        ]
    ]
    digest = sha(compact(messages))
    offer = dict(type='lumo.continuity.offer', version=1, transferId=secrets.token_urlsafe(24),
                 sourceDeviceId=source, targetDeviceId=target, checkpointId='wifi-qa',
                 checkpointDigest=digest, issuedAtMs=now, expiresAtMs=now+600000,
                 nonce=secrets.token_urlsafe(16))
    offer['mac'] = url64(hmac.digest(key, compact(list(offer.values())), 'sha256')).decode()
    cp = dict(id='wifi-qa', title='本周待办', label='电脑发来的任务清单', version=1,
              createdAt=now, permissionMode='full', preset='standard', sourceSnapshotDigest=digest,
              messageCount=len(messages), lastMessageId='answer', payloadDigest=digest)
    state = dict(type='lumo.continuity.checkpoint', version=2, sourceDeviceId=source,
                 targetDeviceId=target, createdAt=now, offer=offer, checkpoint=cp, messages=messages)
    return seal(url64(key).decode(), state).encode('ascii')


def receive_one(listener, android, key, phone, pc):
    if not re.fullmatch('dev_[A-Za-z0-9_-]{32}', phone):
        raise ValueError('invalid phone id')
    print('HONOR_to_PC waiting for Wi-Fi TCP, endpoint and QA identity via USB', flush=True)
    sock, addr = listener.accept()
    with sock:
        if addr[0] != str(android.ip):
            raise ValueError('unexpected address')
        sock.settimeout(10)
        with sock.makefile('rb') as stream:
            header = stream.readline(105)
            if not re.fullmatch(rb'[A-Za-z0-9_-]{32} [a-f0-9]{64}\n', header):
                raise ValueError('invalid header')
            challenge, digest = header.decode('ascii').split()

            def proof(role):
                data = compact(['lumo.lan.v1', role, phone, pc, challenge, digest])
                return hmac.digest(key, data, 'sha256').hex().encode() + b'\n'

            sock.sendall(proof('receiver'))
            if not hmac.compare_digest(stream.readline(80), proof('sender')):
                raise ValueError('sender confirmation')
            capsule = stream.readline(524290)
            if not capsule.endswith(b'\n') or sha(capsule[:-1]) != digest:
                raise ValueError('invalid payload')
            state = restore(url64(key).decode(), capsule[:-1].decode('ascii'))
            offer = state['offer']
            fields = [offer[k] for k in ('type', 'version', 'transferId', 'sourceDeviceId',
                      'targetDeviceId', 'checkpointId', 'checkpointDigest', 'issuedAtMs',
                      'expiresAtMs', 'nonce')]
            signature = url64(hmac.digest(key, compact(fields), 'sha256')).decode()
            if (not hmac.compare_digest(offer['mac'], signature) or state['version'] != 2 or
                    offer['sourceDeviceId'] != phone or offer['targetDeviceId'] != pc or
                    state['sourceDeviceId'] != phone or state['targetDeviceId'] != pc or
                    offer['checkpointDigest'] != sha(compact(state['messages'])) or
                    not offer['issuedAtMs'] - 30000 <= time.time() * 1000 < offer['expiresAtMs'] or
                    [(m['role'], m['content']) for m in state['messages']] !=
                    [('user', '安排本周任务'), ('assistant', '周五核对清单')]):
                raise ValueError('invalid checkpoint')
            sock.sendall(proof('preview'))
            print(f'HONOR_to_PC Wi-Fi TCP verified_preview=true loopback=false payload_bytes={len(capsule)-1}')


def run(serial, usb=False, outbound=False):
    def adb(*args, data=None, check=True):
        return subprocess.run(['adb', '-s', serial, *args], capture_output=True, input=data,
                              timeout=14, check=check).stdout

    def private(*args, **kw):
        return adb('shell', '-T', 'run-as', PKG, *args, **kw)

    init = 'cache/lumo_pc_1230_init.json'
    ready = 'cache/lumo_pc_1230_ready.json'
    key = secrets.token_bytes(32)
    source = 'dev_' + secrets.token_urlsafe(24)
    forward = None
    listener = None
    if usb:
        android = ipaddress.ip_interface('127.0.0.1/8')
    else:
        wifi = adb('shell', 'ip', '-4', '-o', 'addr', 'show', 'wlan0').decode()
        android = ipaddress.ip_interface(re.search(r'inet ([\d.]+/\d+)', wifi).group(1))
        if not android.ip.is_private or android.ip.is_loopback:
            raise ValueError('Wi-Fi address unavailable')
    adb('shell', 'am', 'force-stop', PKG)
    private('rm', '-f', ready)
    try:
        config = dict(source=source, usbControl=usb, key=base64.urlsafe_b64encode(key).decode())
        if outbound:
            route = adb('shell', 'ip', 'route', 'get', HOST).decode()
            if ipaddress.ip_address(HOST) not in android.network or not re.search(
                    r'dev wlan0 .*src ' + re.escape(str(android.ip)) + r'\b', route):
                raise ValueError('no direct Wi-Fi route to local hotspot')
            listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            listener.bind((HOST, 0))
            listener.listen(1)
            listener.settimeout(10)
            config['pcPort'] = listener.getsockname()[1]
        private('tee', init, data=compact(config))
        adb('shell', 'am', 'start', '-W', '-n', PKG + '/com.pocketagent.pocket_agent.MainActivity')
        until = time.monotonic() + 22
        while time.monotonic() < until:
            raw = private('cat', ready, check=False)
            if raw.startswith(b'{') and raw.rstrip().endswith(b'}'):
                break
            time.sleep(.35)
        else:
            raise TimeoutError('registration unavailable')
        info = json.loads(raw)
        if outbound:
            return receive_one(listener, android, key, info['source'], source)
        target = info['target']
        if (ipaddress.ip_address(info['ip']) != android.ip or
                not re.fullmatch('dev_[A-Za-z0-9_-]{32}', target) or not 1024 <= info['port'] <= 65535):
            raise ValueError('invalid receiver')

        def sign(*fields):
            return hmac.digest(key, compact(['lumo.lan.v1', *fields]), 'sha256').hex()

        slot = int(time.time()) // 120
        if info['name'] not in ['Lumo-' + sign('find', source, target, slot + i)[:32] for i in (-1, 0, 1)]:
            raise ValueError('receiver identity or clock')
        if usb:
            forward = int(adb('forward', 'tcp:0', 'tcp:' + str(info['port'])).strip())
            print('USB control only, LAN and discovery not tested', flush=True)
        else:
            print('bootstrap=ADB temporary QA key and endpoint only, verified Android Wi-Fi interface', flush=True)
        capsule = make_checkpoint(source, target, key)
        challenge = secrets.token_urlsafe(24)
        digest = sha(capsule)
        context = (source, target, challenge, digest)
        started = time.monotonic()
        endpoint = (info['ip'], forward or info['port'])
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as route:
            route.connect(endpoint)
            source_ip = route.getsockname()[0]
        with socket.create_connection(endpoint, timeout=12, source_address=(source_ip, 0)) as sock:
            print(f'connected_ms={round((time.monotonic()-started)*1000)}', flush=True)
            local = ipaddress.ip_address(sock.getsockname()[0])
            if local not in android.network or local.is_loopback != usb or (not usb and local == android.ip):
                raise ValueError('unexpected route')
            with sock.makefile('rb') as reply:
                sock.sendall((challenge+' '+digest+'\n').encode())
                proof = reply.readline(80)
                print('challenge reply bytes', len(proof), 'is_expected_format',
                      bool(re.fullmatch(rb'[a-f0-9]{64}\n', proof)),
                      'elapsed_ms', round((time.monotonic()-started)*1000), flush=True)
                if not hmac.compare_digest(proof, (sign('receiver', *context)+'\n').encode()):
                    raise ValueError('peer confirmation')
                sock.sendall((sign('sender', *context)+'\n').encode()+capsule+b'\n')
                if not hmac.compare_digest(reply.readline(80), (sign('preview', *context)+'\n').encode()):
                    raise ValueError('missing preview receipt')
        label = 'USB_CONTROL loopback=true' if usb else 'Wi-Fi TCP same_subnet=true loopback=false'
        print(f'PC_to_HONOR {label} verified_preview=true payload_bytes={len(capsule)} '
              f'elapsed_ms={round((time.monotonic()-started)*1000)}')
    finally:
        if listener is not None:
            listener.close()
        if forward is not None:
            adb('forward', '--remove', 'tcp:' + str(forward), check=False)
        private('rm', '-f', init, ready, check=False)


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--serial', required=True)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument('--usb-control', action='store_true')
    modes.add_argument('--phone-sends', action='store_true')
    args = parser.parse_args()
    run(args.serial, args.usb_control, args.phone_sends)
