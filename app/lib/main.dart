import 'package:material_ui/material_ui.dart';

import 'state/session.dart';
import 'ui/home_screen.dart';
import 'ui/login_screen.dart';

void main() {
  runApp(VeilleApp(session: Session()..load()));
}

class VeilleApp extends StatelessWidget {
  const VeilleApp({super.key, required this.session});

  final Session session;

  static ThemeData _theme(Brightness brightness) => ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF2F6F73),
          brightness: brightness,
        ),
        visualDensity: VisualDensity.standard,
      );

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Veille',
      debugShowCheckedModeBanner: false,
      theme: _theme(Brightness.light),
      darkTheme: _theme(Brightness.dark),
      home: ListenableBuilder(
        listenable: session,
        builder: (context, _) {
          if (!session.loaded) {
            return const Scaffold(body: Center(child: CircularProgressIndicator()));
          }
          final api = session.api;
          if (api == null) return LoginScreen(session: session);
          return HomeScreen(
            key: ObjectKey(api),
            api: api,
            onLogout: session.logout,
          );
        },
      ),
    );
  }
}
