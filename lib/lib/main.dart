import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'app_state.dart';
import 'notification_service.dart';
import 'screens/splash_screen.dart';
import 'theme.dart';

final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final state = AppState();
  await state.load();

  // Alarmas del sistema: se programan a partir de los recordatorios.
  final alarmas = NotificationService(navigatorKey: _navigatorKey);
  try {
    await alarmas.init(state);
    state.alarmas = alarmas;
    state.reprogramarAlarmas();
  } catch (_) {
    // Si el sistema de notificaciones falla, la app sigue funcionando.
  }

  runApp(ChangeNotifierProvider.value(value: state, child: const MediHoraApp()));
}

class MediHoraApp extends StatefulWidget {
  const MediHoraApp({super.key});

  @override
  State<MediHoraApp> createState() => _MediHoraAppState();
}

class _MediHoraAppState extends State<MediHoraApp>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Al volver a la app se recalcula la ventana de alarmas (avanza cada día)
  /// y se actualiza el estado de las tomas.
  @override
  void didChangeAppLifecycleState(AppLifecycleState estado) {
    if (estado == AppLifecycleState.resumed) {
      context.read<AppState>().reprogramarAlarmas();
    }
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'MediHora',
        navigatorKey: _navigatorKey,
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        home: const SplashScreen(),
      );
}
