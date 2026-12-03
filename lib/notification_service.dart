import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import 'alarm_scheduler.dart';
import 'app_state.dart';
import 'screens/botiquin_screen.dart';
import 'screens/notificacion_screen.dart';

/// Alarmas del sistema con notificaciones locales programadas.
///
/// Se programan ocurrencias concretas (próximos días) en lugar de repeticiones
/// semanales, porque cada recordatorio tiene fechas de inicio y fin, y una
/// toma ya registrada debe cancelar su aviso. El plan se recalcula cada vez
/// que cambian los datos y al abrir o reanudar la app.
class NotificationService implements AlarmaScheduler {
  static const String _canalId = 'recordatorios_medicamentos';
  static const int _idPrueba = 900000;
  static const int _idAvisoBase = 910000;
  int _contadorAvisos = 0;

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  final GlobalKey<NavigatorState> navigatorKey;

  AppState? _app;
  bool _listo = false;
  String? _pendienteAbrir;

  NotificationService({required this.navigatorKey});

  bool get _plataformaSoportada =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  Future<void> init(AppState app) async {
    _app = app;
    if (!_plataformaSoportada) return;

    // Se programan instantes absolutos (en UTC), así que no hace falta
    // conocer la zona horaria local: la hora de pared se resuelve con
    // DateTime local al crear el plan.
    tzdata.initializeTimeZones();

    await _plugin.initialize(
      const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        // Los permisos se piden desde la app, no al iniciar.
        iOS: DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
        ),
      ),
      onDidReceiveNotificationResponse: (r) => _alTocar(r.payload),
    );
    _listo = true;

    // App abierta desde una notificación (estaba cerrada).
    final detalles = await _plugin.getNotificationAppLaunchDetails();
    if (detalles?.didNotificationLaunchApp ?? false) {
      _pendienteAbrir = detalles!.notificationResponse?.payload;
    }
  }

  // ---------- Navegación al tocar ----------
  void _alTocar(String? payload) {
    if (payload == null || payload.isEmpty) return;
    if (!_abrir(payload)) _pendienteAbrir = payload;
  }

  /// Abre el recordatorio pendiente (si lo hay). Lo llama la pantalla
  /// principal cuando ya hay una sesión.
  @override
  void abrirPendiente() {
    final p = _pendienteAbrir;
    if (p == null) return;
    _pendienteAbrir = null;
    _abrir(p);
  }

  /// Payloads: `toma:<medId>` abre el recordatorio; `stock:<medId>` abre el
  /// botiquín. Devuelve `false` si todavía no hay sesión o navegador.
  bool _abrir(String payload) {
    final app = _app;
    final nav = navigatorKey.currentState;
    if (app == null || nav == null || app.current == null) return false;
    final i = payload.indexOf(':');
    final tipo = i < 0 ? 'toma' : payload.substring(0, i);
    final medId = i < 0 ? payload : payload.substring(i + 1);

    if (tipo == 'stock') {
      nav.push(MaterialPageRoute(builder: (_) => const BotiquinScreen()));
      return true;
    }
    for (final m in app.visibleMeds) {
      if (m.id == medId) {
        nav.push(MaterialPageRoute(builder: (_) => NotificacionScreen(med: m)));
        return true;
      }
    }
    return true; // el medicamento ya no existe o no es accesible
  }

  // ---------- Permisos ----------
  AndroidFlutterLocalNotificationsPlugin? get _android => _plugin
      .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();

  IOSFlutterLocalNotificationsPlugin? get _ios => _plugin
      .resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>();

  @override
  Future<EstadoAlarmas> estado() async {
    if (!_plataformaSoportada || !_listo) return EstadoAlarmas.noSoportado;
    try {
      if (Platform.isAndroid) {
        final a = _android;
        return EstadoAlarmas(
          soportado: true,
          notificacionesPermitidas: await a?.areNotificationsEnabled() ?? false,
          alarmasExactas: await a?.canScheduleExactNotifications() ?? false,
        );
      }
      final p = await _ios?.checkPermissions();
      return EstadoAlarmas(
        soportado: true,
        notificacionesPermitidas: p?.isEnabled ?? false,
        alarmasExactas: true,
      );
    } catch (_) {
      return EstadoAlarmas.noSoportado;
    }
  }

  @override
  Future<EstadoAlarmas> solicitarPermisos() async {
    if (!_plataformaSoportada || !_listo) return EstadoAlarmas.noSoportado;
    try {
      if (Platform.isAndroid) {
        final a = _android;
        await a?.requestNotificationsPermission();
        if (!(await a?.canScheduleExactNotifications() ?? true)) {
          await a?.requestExactAlarmsPermission();
        }
      } else {
        await _ios?.requestPermissions(alert: true, badge: true, sound: true);
      }
    } catch (_) {}
    return estado();
  }

  // ---------- Programación ----------
  NotificationDetails _detalles() => const NotificationDetails(
        android: AndroidNotificationDetails(
          _canalId,
          'Recordatorios de medicamentos',
          channelDescription: 'Avisos de las tomas programadas',
          importance: Importance.high,
          priority: Priority.high,
          category: AndroidNotificationCategory.reminder,
          visibility: NotificationVisibility.private,
        ),
        iOS: DarwinNotificationDetails(
          presentAlert: true,
          presentSound: true,
          presentBadge: false,
        ),
      );

  Future<AndroidScheduleMode> _modo() async {
    if (!Platform.isAndroid) return AndroidScheduleMode.exactAllowWhileIdle;
    final exactas = await _android?.canScheduleExactNotifications() ?? false;
    return exactas
        ? AndroidScheduleMode.exactAllowWhileIdle
        : AndroidScheduleMode.inexactAllowWhileIdle;
  }

  @override
  Future<void> reprogramar(List<AlarmaPlan> plan) async {
    if (!_plataformaSoportada || !_listo) return;
    try {
      await _plugin.cancelAll();
      if (plan.isEmpty) return;
      final modo = await _modo();
      final detalles = _detalles();
      for (final a in plan) {
        await _plugin.zonedSchedule(
          a.id,
          a.titulo,
          a.cuerpo,
          tz.TZDateTime.from(a.cuando, tz.UTC),
          detalles,
          androidScheduleMode: modo,
          uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
          payload: a.payload,
        );
      }
    } catch (_) {
      // Un fallo del sistema de notificaciones no debe afectar a la app.
    }
  }

  @override
  Future<void> avisarAhora(String titulo, String cuerpo,
      {String? payload}) async {
    if (!_plataformaSoportada || !_listo) return;
    try {
      _contadorAvisos = (_contadorAvisos + 1) % 1000;
      await _plugin.show(
        _idAvisoBase + _contadorAvisos,
        titulo,
        cuerpo,
        _detalles(),
        payload: payload,
      );
    } catch (_) {}
  }

  @override
  Future<void> probar({int segundos = 10}) async {
    if (!_plataformaSoportada || !_listo) return;
    try {
      await _plugin.zonedSchedule(
        _idPrueba,
        'MediHora',
        'Esta es una alarma de prueba.',
        tz.TZDateTime.from(
            DateTime.now().add(Duration(seconds: segundos)), tz.UTC),
        _detalles(),
        androidScheduleMode: await _modo(),
        uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
      );
    } catch (_) {}
  }
}
