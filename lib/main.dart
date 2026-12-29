import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'pages/chat_page.dart';
import 'store.dart';
import 'theme.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.dark,
  ));
  final store = AppStore();
  await store.load();
  runApp(PocketAgentApp(store: store));
}

class PocketAgentApp extends StatelessWidget {
  final AppStore store;
  const PocketAgentApp({super.key, required this.store});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: store,
      builder: (context, _) {
        final mode = switch (store.themeMode) {
          'light' => ThemeMode.light,
          'dark' => ThemeMode.dark,
          _ => ThemeMode.system,
        };
        return MaterialApp(
          title: 'Lumo',
          debugShowCheckedModeBanner: false,
          theme: buildAppTheme(Brightness.light),
          darkTheme: buildAppTheme(Brightness.dark),
          themeMode: mode,
          builder: (context, child) {
            final mq = MediaQuery.of(context);
            return MediaQuery(
              data: mq.copyWith(
                textScaler: TextScaler.linear(store.fontScale),
              ),
              child: child ?? const SizedBox.shrink(),
            );
          },
          home: _Root(store: store),
        );
      },
    );
  }
}

class _Root extends StatelessWidget {
  final AppStore store;
  const _Root({required this.store});

  @override
  Widget build(BuildContext context) {
    final session = store.currentSession;
    if (session == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return ChatPage(
      key: ValueKey<String>(session.id),
      store: store,
      session: session,
    );
  }
}