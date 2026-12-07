import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'sync_service.dart';
import 'app_state.dart';
import 'biometria_service.dart';
import 'notification_service.dart';
import 'screens/bloqueo_screen.dart';
import 'screens/splash_screen.dart';
import 'theme.dart';
import 'package:firebase_core/firebase_core.dart';
import 'firebase_options.dart';



final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform);

    final state = AppState();
    state.sync = SyncService(state);
    await state.load();

    // Huella o rostro para desbloquear (el PIN siempre es el respaldo).
    state.biometria = BiometriaService();

    // Alarmas del sistema: se programan a partir de los recordatorios.
    final alarmas = NotificationService(navigatorKey: _navigatorKey);
    try {
      await alarmas.init(state);
      state.alarmas = alarmas;
      state.reprogramarAlarmas();
    } catch (_) {
      // Si el sistema de notificaciones falla, la app sigue funcionando.
    }

    runApp(ChangeNotifierProvider.value(
        value: state, child: const MediHoraApp()));
  } catch (e, s) {
    runApp(_PantallaErrorInicio(detalle: '$e\n\n$s'));
  }
}

class _PantallaErrorInicio extends StatelessWidget {
  const _PantallaErrorInicio({required this.detalle});
  final String detalle;

  @override
  Widget build(BuildContext context) => MaterialApp(
        home: Scaffold(
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('MediHora no pudo iniciar',
                        style: TextStyle(
                            fontSize: 20, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 12),
                    SelectableText(detalle),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
}
class MediHoraApp extends StatefulWidget {
  const MediHoraApp({super.key});

  @override
  State<MediHoraApp> createState() => _MediHoraAppState();
}

class _MediHoraAppState extends State<MediHoraApp>
    with WidgetsBindingObserver {
  DateTime? _pausadaEn;
  bool _cubrir = false;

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

  @override
  void didChangeAppLifecycleState(AppLifecycleState estado) {
    final app = context.read<AppState>();
    switch (estado) {
      case AppLifecycleState.resumed:
        // Si estuvo fuera más tiempo del configurado, pide el PIN.
        final fuera = _pausadaEn;
        if (fuera != null &&
            app.tienePin &&
            DateTime.now().difference(fuera).inSeconds >=
                app.config.bloqueoSegundos) {
          app.bloquear();
        }
        _pausadaEn = null;
        setState(() => _cubrir = false);
        // La ventana de alarmas avanza cada día y las tomas pueden haber
        // vencido mientras la app estaba cerrada.
        app.refrescarNotificaciones();
        app.reprogramarAlarmas();
      case AppLifecycleState.inactive:
        // Oculta el contenido en el selector de aplicaciones recientes.
        if (app.current != null) setState(() => _cubrir = true);
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        _pausadaEn ??= DateTime.now();
        if (app.current != null) setState(() => _cubrir = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final cfg = app.current == null ? null : app.config;

    return MaterialApp(
      title: 'MediHora',
      navigatorKey: _navigatorKey,
      debugShowCheckedModeBanner: false,
      theme: buildTheme(altoContraste: cfg?.altoContraste ?? false),
      builder: (context, child) {
        final mq = MediaQuery.of(context);
        final escala = cfg?.escalaTexto ?? 1.0;

        // Tamaño de texto de la app combinado con el del sistema.
        final contenido = MediaQuery(
          data: mq.copyWith(
            textScaler: TextScaler.linear(mq.textScaler.scale(1.0) * escala),
            boldText: mq.boldText || (cfg?.altoContraste ?? false),
          ),
          child: child ?? const SizedBox.shrink(),
        );

        return Stack(
          fit: StackFit.expand,
          children: [
            contenido,
            // Pantalla de bloqueo por encima de toda la app.
            if (app.current != null && app.bloqueada)
              const Positioned.fill(child: BloqueoScreen()),
            // Cubierta de privacidad en segundo plano.
            if (_cubrir && app.current != null)
              const Positioned.fill(
                child: ColoredBox(
                  color: kFondo,
                  child: Center(
                    child: Icon(Icons.medication_rounded,
                        size: 72, color: kPrimario),
                  ),
                ),
              ),
          ],
        );
      },
      home: const SplashScreen(),
    );
  }
}
