/// Una alarma del sistema planificada (notificación local programada).
class AlarmaPlan {
  final int id;
  final DateTime cuando;
  final String titulo;
  final String cuerpo;

  /// Identificador del medicamento; sirve para abrir la pantalla correcta al
  /// tocar la notificación.
  final String payload;

  const AlarmaPlan({
    required this.id,
    required this.cuando,
    required this.titulo,
    required this.cuerpo,
    required this.payload,
  });
}

/// Estado de los permisos necesarios para que las alarmas suenen.
class EstadoAlarmas {
  /// `false` cuando la plataforma no admite alarmas (por ejemplo, web).
  final bool soportado;
  final bool notificacionesPermitidas;

  /// En Android 12+ se necesita el permiso de alarmas exactas para que
  /// suenen a la hora indicada; sin él pueden retrasarse varios minutos.
  final bool alarmasExactas;

  const EstadoAlarmas({
    required this.soportado,
    required this.notificacionesPermitidas,
    required this.alarmasExactas,
  });

  static const noSoportado = EstadoAlarmas(
      soportado: false, notificacionesPermitidas: false, alarmasExactas: false);

  bool get todoListo => soportado && notificacionesPermitidas && alarmasExactas;
}

/// Contrato entre la lógica de la app y el sistema de notificaciones. La
/// implementación real está en `notification_service.dart`; las pruebas usan
/// una versión falsa.
abstract class AlarmaScheduler {
  /// Reemplaza todas las alarmas programadas por [plan]. Con un plan vacío
  /// cancela todo (por ejemplo, al cerrar sesión).
  Future<void> reprogramar(List<AlarmaPlan> plan);

  Future<EstadoAlarmas> estado();

  /// Solicita los permisos de notificaciones y alarmas exactas.
  Future<EstadoAlarmas> solicitarPermisos();

  /// Programa una alarma de prueba dentro de [segundos].
  Future<void> probar({int segundos = 10});

  /// Muestra una notificación inmediata (por ejemplo, existencias bajas).
  /// El [payload] indica qué abrir al tocarla: `toma:<id>` o `stock:<id>`.
  Future<void> avisarAhora(String titulo, String cuerpo, {String? payload});

  /// Abre la pantalla del recordatorio si la app se inició desde una
  /// notificación.
  void abrirPendiente() {}
}
