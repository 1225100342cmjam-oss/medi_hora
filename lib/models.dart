import 'dart:convert';

import 'package:crypto/crypto.dart';

// ---------------------------------------------------------------------------
// Valores controlados (enumeraciones)
// ---------------------------------------------------------------------------

/// Perfil principal de la cuenta. El acceso a los datos de otra persona NO
/// depende de este valor: lo determina un Vínculo de Cuidado autorizado.
enum Rol { paciente, cuidador }

extension RolX on Rol {
  String get label => switch (this) {
        Rol.paciente => 'Paciente',
        Rol.cuidador => 'Cuidador',
      };
}

enum EstadoCuenta { activa, inactiva, suspendida }

extension EstadoCuentaX on EstadoCuenta {
  String get label => switch (this) {
        EstadoCuenta.activa => 'Activa',
        EstadoCuenta.inactiva => 'Inactiva',
        EstadoCuenta.suspendida => 'Suspendida',
      };
}

enum TipoConsentimiento { tratamientoDatosSalud, compartirConCuidadores }

extension TipoConsentimientoX on TipoConsentimiento {
  String get label => switch (this) {
        TipoConsentimiento.tratamientoDatosSalud =>
          'Tratamiento de datos de salud',
        TipoConsentimiento.compartirConCuidadores =>
          'Compartir información con cuidadores',
      };
}

enum EstadoVinculo { pendiente, activo, rechazado, revocado }

extension EstadoVinculoX on EstadoVinculo {
  String get label => switch (this) {
        EstadoVinculo.pendiente => 'Invitación pendiente',
        EstadoVinculo.activo => 'Activo',
        EstadoVinculo.rechazado => 'Rechazado',
        EstadoVinculo.revocado => 'Revocado',
      };
}

/// Permisos granulares de un Vínculo de Cuidado.
enum Permiso {
  consultarTomas,
  consultarExistencias,
  recibirAlertas,
  editarMedicamentos,
  registrarTomas,
}

extension PermisoX on Permiso {
  String get label => switch (this) {
        Permiso.consultarTomas => 'Consultar medicamentos y tomas',
        Permiso.consultarExistencias => 'Consultar existencias',
        Permiso.recibirAlertas => 'Recibir alertas',
        Permiso.editarMedicamentos => 'Editar medicamentos y existencias',
        Permiso.registrarTomas => 'Registrar tomas en nombre del paciente',
      };
}

enum EstadoToma { pendiente, tomada, omitida, pospuesta }

extension EstadoTomaX on EstadoToma {
  String get label => switch (this) {
        EstadoToma.pendiente => 'Pendiente',
        EstadoToma.tomada => 'Tomada',
        EstadoToma.omitida => 'Omitida',
        EstadoToma.pospuesta => 'Pospuesta',
      };
}

enum EstadoExistencia { normal, bajo, agotado }

extension EstadoExistenciaX on EstadoExistencia {
  String get label => switch (this) {
        EstadoExistencia.normal => 'Disponible',
        EstadoExistencia.bajo => 'Existencias bajas',
        EstadoExistencia.agotado => 'Agotado',
      };
}

enum CanalNotificacion { enApp, correo, sms }

extension CanalNotificacionX on CanalNotificacion {
  String get label => switch (this) {
        CanalNotificacion.enApp => 'En la aplicación',
        CanalNotificacion.correo => 'Correo electrónico',
        CanalNotificacion.sms => 'Mensaje de texto (SMS)',
      };
}

T _porNombre<T extends Enum>(List<T> valores, Object? nombre, T porDefecto) {
  for (final v in valores) {
    if (v.name == nombre) return v;
  }
  return porDefecto;
}

// ---------------------------------------------------------------------------
// Usuario
// ---------------------------------------------------------------------------

class AppUser {
  String nombre;
  final String email;
  String? telefono;
  DateTime fechaNacimiento;

  /// `true` cuando la fecha proviene de una edad antigua (migración) y debe
  /// ser corregida por la persona usuaria.
  bool fechaNacimientoEstimada;

  final Rol rol;
  EstadoCuenta estado;
  final DateTime creadoEn;

  /// Hash PBKDF2 (base64) y sal. Nunca se guarda la contraseña.
  String passwordHash;
  String passwordSalt;
  int passwordIter;

  /// PIN de acceso a la app (4 a 6 dígitos), guardado solo como hash.
  String? pinHash, pinSalt;
  int pinIter;

  /// Solo se llena al leer datos de versiones anteriores; se convierte a hash
  /// durante la carga y no se serializa.
  String? legacyPassword;

  AppUser({
    required this.nombre,
    required this.email,
    required this.fechaNacimiento,
    required this.rol,
    this.telefono,
    this.fechaNacimientoEstimada = false,
    this.estado = EstadoCuenta.activa,
    DateTime? creadoEn,
    this.passwordHash = '',
    this.passwordSalt = '',
    this.passwordIter = 0,
    this.pinHash,
    this.pinSalt,
    this.pinIter = 0,
    this.legacyPassword,
  }) : creadoEn = creadoEn ?? DateTime.now();

  /// La edad se calcula; no se almacena.
  int get edad {
    final h = DateTime.now();
    var e = h.year - fechaNacimiento.year;
    if (h.month < fechaNacimiento.month ||
        (h.month == fechaNacimiento.month && h.day < fechaNacimiento.day)) {
      e--;
    }
    return e < 0 ? 0 : e;
  }

  Map<String, dynamic> toJson() => {
        'nombre': nombre,
        'email': email,
        'telefono': telefono,
        'fechaNacimiento': fechaNacimiento.toIso8601String(),
        'fechaNacimientoEstimada': fechaNacimientoEstimada,
        'rol': rol.name,
        'estado': estado.name,
        'creadoEn': creadoEn.toIso8601String(),
        'passwordHash': passwordHash,
        'passwordSalt': passwordSalt,
        'passwordIter': passwordIter,
        'pinHash': pinHash,
        'pinSalt': pinSalt,
        'pinIter': pinIter,
      };

  factory AppUser.fromJson(Map<String, dynamic> j) {
    final fn = j['fechaNacimiento'] as String?;
    final edadAntigua = (j['edad'] as num?)?.toInt() ?? 0;
    final ahora = DateTime.now();
    return AppUser(
      nombre: j['nombre'],
      email: j['email'],
      telefono: j['telefono'] as String?,
      fechaNacimiento:
          fn != null ? DateTime.parse(fn) : DateTime(ahora.year - edadAntigua, 7, 1),
      fechaNacimientoEstimada:
          fn == null ? true : (j['fechaNacimientoEstimada'] == true),
      rol: _porNombre(Rol.values, j['rol'], Rol.paciente),
      estado: _porNombre(EstadoCuenta.values, j['estado'], EstadoCuenta.activa),
      creadoEn:
          j['creadoEn'] != null ? DateTime.parse(j['creadoEn']) : ahora,
      passwordHash: (j['passwordHash'] as String?) ?? '',
      passwordSalt: (j['passwordSalt'] as String?) ?? '',
      passwordIter: (j['passwordIter'] as num?)?.toInt() ?? 0,
      pinHash: j['pinHash'] as String?,
      pinSalt: j['pinSalt'] as String?,
      pinIter: (j['pinIter'] as num?)?.toInt() ?? 0,
      legacyPassword: j['password'] as String?,
    );
  }
}
/// Redondea a milésimas para evitar errores de punto flotante.
double redondearUnidades(double v) => (v * 1000).round() / 1000;

/// Convierte "1/4", "1 1/2", "0.25", "0,5", "¼", "1½" a número.
/// Devuelve null si el texto no es válido.
double? parseUnidades(String? texto) {
  var t = (texto ?? '').trim().replaceAll(',', '.');
  t = t
      .replaceAll('¼', ' 1/4')
      .replaceAll('½', ' 1/2')
      .replaceAll('¾', ' 3/4')
      .trim();
  if (t.isEmpty) return null;

  double? fraccion(String s) {
    final p = s.split('/');
    if (p.length != 2) return null;
    final a = double.tryParse(p[0].trim());
    final b = double.tryParse(p[1].trim());
    if (a == null || b == null || b == 0) return null;
    return a / b;
  }

  final partes = t.split(RegExp(r'\s+'));
  double? total;
  if (partes.length == 1) {
    total = partes[0].contains('/')
        ? fraccion(partes[0])
        : double.tryParse(partes[0]);
  } else if (partes.length == 2 &&
      !partes[0].contains('/') &&
      partes[1].contains('/')) {
    final entero = double.tryParse(partes[0]);
    final fr = fraccion(partes[1]);
    total = (entero == null || fr == null) ? null : entero + fr;
  }
  if (total == null || total.isNaN || total.isInfinite) return null;
  return redondearUnidades(total);
}

/// 0.25 -> "¼", 1.5 -> "1½", 20 -> "20".
String formatoUnidades(double valor) {
  final v = redondearUnidades(valor);
  final entero = v.floor();
  final resto = redondearUnidades(v - entero);
  if (resto == 0) return '$entero';
  final fr = {0.25: '¼', 0.5: '½', 0.75: '¾'};
  final s = fr[resto];
  if (s != null) return entero == 0 ? s : '$entero$s';
  return v
      .toStringAsFixed(3)
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '');
}
// ---------------------------------------------------------------------------
// Medicamento
// ---------------------------------------------------------------------------

class Medicamento {
  final String id, pacienteEmail;
  String nombre, dosis, hora, info; // hora en formato HH:mm

  /// Un medicamento con tomas registradas se archiva (activo = false) en
  /// lugar de eliminarse.
  bool activo;

  
  double cantidadPorToma;

  String? creadoPor, actualizadoPor;
  DateTime? actualizadoEn;

  Medicamento({
    required this.id,
    required this.nombre,
    required this.dosis,
    required this.hora,
    required this.info,
    required this.pacienteEmail,
    this.activo = true,
    this.cantidadPorToma = 1.0,
    this.creadoPor,
    this.actualizadoPor,
    this.actualizadoEn,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'nombre': nombre,
        'dosis': dosis,
        'hora': hora,
        'info': info,
        'pacienteEmail': pacienteEmail,
        'activo': activo,
        'cantidadPorToma': cantidadPorToma,
        'creadoPor': creadoPor,
        'actualizadoPor': actualizadoPor,
        'actualizadoEn': actualizadoEn?.toIso8601String(),
      };

  factory Medicamento.fromJson(Map<String, dynamic> j) => Medicamento(
        id: j['id'],
        nombre: j['nombre'],
        dosis: j['dosis'],
        hora: j['hora'],
        info: j['info'] ?? '',
        pacienteEmail: j['pacienteEmail'],
        activo: j['activo'] != false,
        cantidadPorToma: (j['cantidadPorToma'] as num?)?.toDouble() ?? 1.0,
        creadoPor: (j['creadoPor'] as String?) ?? j['pacienteEmail'],
        actualizadoPor: j['actualizadoPor'] as String?,
        actualizadoEn: j['actualizadoEn'] != null
            ? DateTime.parse(j['actualizadoEn'])
            : null,
      );
}

// ---------------------------------------------------------------------------
// Recordatorio
// ---------------------------------------------------------------------------

enum DiaSemana { lunes, martes, miercoles, jueves, viernes, sabado, domingo }

extension DiaSemanaX on DiaSemana {
  String get label => switch (this) {
        DiaSemana.lunes => 'Lunes',
        DiaSemana.martes => 'Martes',
        DiaSemana.miercoles => 'Miércoles',
        DiaSemana.jueves => 'Jueves',
        DiaSemana.viernes => 'Viernes',
        DiaSemana.sabado => 'Sábado',
        DiaSemana.domingo => 'Domingo',
      };

  String get corto => switch (this) {
        DiaSemana.lunes => 'Lun',
        DiaSemana.martes => 'Mar',
        DiaSemana.miercoles => 'Mié',
        DiaSemana.jueves => 'Jue',
        DiaSemana.viernes => 'Vie',
        DiaSemana.sabado => 'Sáb',
        DiaSemana.domingo => 'Dom',
      };

  /// Coincide con `DateTime.weekday` (lunes = 1 ... domingo = 7).
  int get weekday => index + 1;
}

DateTime soloFecha(DateTime d) => DateTime(d.year, d.month, d.day);

/// Horario de un medicamento. Un medicamento puede tener varios recordatorios
/// (por ejemplo, 08:00 y 20:00, o solo fines de semana).
class Recordatorio {
  final String id, medId, pacienteEmail;

  /// Formato 24 h `HH:mm`.
  String hora;
  Set<DiaSemana> dias;
  DateTime fechaInicio;
  DateTime? fechaFin;
  bool activo;
  String? creadoPor, actualizadoPor;

  Recordatorio({
    required this.id,
    required this.medId,
    required this.pacienteEmail,
    required this.hora,
    Set<DiaSemana>? dias,
    DateTime? fechaInicio,
    this.fechaFin,
    this.activo = true,
    this.creadoPor,
    this.actualizadoPor,
  })  : dias = dias ?? {...DiaSemana.values},
        fechaInicio = soloFecha(fechaInicio ?? DateTime.now());

  static final RegExp _formatoHora = RegExp(r'^([01]\d|2[0-3]):[0-5]\d$');

  static bool horaValida(String h) => _formatoHora.hasMatch(h);

  /// Normaliza `8:5` o `8:05` a `08:05`; devuelve `null` si no es válida.
  static String? normalizarHora(String h) {
    final m = RegExp(r'^(\d{1,2}):(\d{1,2})$').firstMatch(h.trim());
    if (m == null) return null;
    final r = '${m.group(1)!.padLeft(2, '0')}:${m.group(2)!.padLeft(2, '0')}';
    return horaValida(r) ? r : null;
  }

  int get minutosDelDia {
    final p = hora.split(':');
    return (int.tryParse(p.first) ?? 0) * 60 +
        (p.length > 1 ? (int.tryParse(p[1]) ?? 0) : 0);
  }

  /// ¿Corresponde programar este recordatorio en [dia]?
  bool aplicaEn(DateTime dia) {
    if (!activo) return false;
    final d = soloFecha(dia);
    if (!dias.contains(DiaSemana.values[d.weekday - 1])) return false;
    if (d.isBefore(fechaInicio)) return false;
    final fin = fechaFin;
    if (fin != null && d.isAfter(soloFecha(fin))) return false;
    return true;
  }

  String get diasLabel {
    if (dias.length == 7) return 'Todos los días';
    final orden = DiaSemana.values.where(dias.contains).toList();
    if (orden.length == 5 && !dias.contains(DiaSemana.sabado) && !dias.contains(DiaSemana.domingo)) {
      return 'Lunes a viernes';
    }
    if (orden.length == 2 && dias.contains(DiaSemana.sabado) && dias.contains(DiaSemana.domingo)) {
      return 'Fines de semana';
    }
    return orden.map((d) => d.corto).join(', ');
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'medId': medId,
        'pacienteEmail': pacienteEmail,
        'hora': hora,
        'dias': dias.map((d) => d.name).toList(),
        'fechaInicio': fechaInicio.toIso8601String(),
        'fechaFin': fechaFin?.toIso8601String(),
        'activo': activo,
        'creadoPor': creadoPor,
        'actualizadoPor': actualizadoPor,
      };

  factory Recordatorio.fromJson(Map<String, dynamic> j) => Recordatorio(
        id: j['id'],
        medId: j['medId'],
        pacienteEmail: j['pacienteEmail'],
        hora: j['hora'],
        dias: {
          for (final n in (j['dias'] as List? ?? const []))
            _porNombre(DiaSemana.values, n, DiaSemana.lunes),
        },
        fechaInicio: DateTime.parse(j['fechaInicio']),
        fechaFin:
            j['fechaFin'] != null ? DateTime.parse(j['fechaFin']) : null,
        activo: j['activo'] != false,
        creadoPor: j['creadoPor'] as String?,
        actualizadoPor: j['actualizadoPor'] as String?,
      );
}

// ---------------------------------------------------------------------------
// Vínculo de Cuidado
// ---------------------------------------------------------------------------

/// Vínculo de Cuidado entre un paciente y un cuidador.
///
/// `cuidadorEmail` apunta a una cuenta registrada. Los vínculos antiguos, que
/// eran solo un contacto (sin cuenta), tienen `cuidadorEmail == null` y no
/// otorgan acceso a ningún dato.
class Cuidador {
  final String id, pacienteEmail;
  String nombre, parentesco, contacto;
  String? cuidadorEmail;
  EstadoVinculo estado;
  Set<Permiso> permisos;
  DateTime fechaInicio;
  DateTime? fechaRevocacion;

  Cuidador({
    required this.id,
    required this.nombre,
    required this.parentesco,
    required this.contacto,
    required this.pacienteEmail,
    this.cuidadorEmail,
    this.estado = EstadoVinculo.activo,
    Set<Permiso>? permisos,
    DateTime? fechaInicio,
    this.fechaRevocacion,
  })  : permisos = permisos ?? <Permiso>{},
        fechaInicio = fechaInicio ?? DateTime.now();

  bool get soloContacto => cuidadorEmail == null;

  Map<String, dynamic> toJson() => {
        'id': id,
        'nombre': nombre,
        'parentesco': parentesco,
        'contacto': contacto,
        'pacienteEmail': pacienteEmail,
        'cuidadorEmail': cuidadorEmail,
        'estado': estado.name,
        'permisos': permisos.map((p) => p.name).toList(),
        'fechaInicio': fechaInicio.toIso8601String(),
        'fechaRevocacion': fechaRevocacion?.toIso8601String(),
      };

  factory Cuidador.fromJson(Map<String, dynamic> j) => Cuidador(
        id: j['id'],
        nombre: j['nombre'],
        parentesco: j['parentesco'],
        contacto: j['contacto'],
        pacienteEmail: j['pacienteEmail'],
        cuidadorEmail: j['cuidadorEmail'] as String?,
        estado: _porNombre(EstadoVinculo.values, j['estado'], EstadoVinculo.activo),
        permisos: {
          for (final n in (j['permisos'] as List? ?? const []))
            _porNombre(Permiso.values, n, Permiso.consultarTomas),
        },
        fechaInicio: j['fechaInicio'] != null
            ? DateTime.parse(j['fechaInicio'])
            : DateTime.now(),
        fechaRevocacion: j['fechaRevocacion'] != null
            ? DateTime.parse(j['fechaRevocacion'])
            : null,
      );
}

// ---------------------------------------------------------------------------
// Toma
// ---------------------------------------------------------------------------

/// Registro de una toma (alimenta Historial y Racha).
///
/// `fecha` es la fecha de registro; `programadaPara` es la hora que
/// correspondía según el medicamento.
class Toma {
  final String id, medId, nombre, dosis, pacienteEmail;

  /// Recordatorio que originó la toma; `null` en tomas antiguas o fuera de
  /// horario.
  final String? recordatorioId;
  final DateTime fecha;
  final EstadoToma estado;
  final DateTime? programadaPara;
  final String registradaPor;
  final bool tardia;
  final String? nota;

  Toma({
    required this.id,
    required this.medId,
    required this.nombre,
    required this.dosis,
    required this.pacienteEmail,
    required this.fecha,
    this.recordatorioId,
    this.estado = EstadoToma.tomada,
    this.programadaPara,
    String? registradaPor,
    this.tardia = false,
    this.nota,
  }) : registradaPor = registradaPor ?? pacienteEmail;

  Map<String, dynamic> toJson() => {
        'id': id,
        'medId': medId,
        'nombre': nombre,
        'dosis': dosis,
        'pacienteEmail': pacienteEmail,
        'recordatorioId': recordatorioId,
        'fecha': fecha.toIso8601String(),
        'estado': estado.name,
        'programadaPara': programadaPara?.toIso8601String(),
        'registradaPor': registradaPor,
        'tardia': tardia,
        'nota': nota,
      };

  factory Toma.fromJson(Map<String, dynamic> j) => Toma(
        id: j['id'],
        medId: j['medId'],
        nombre: j['nombre'],
        dosis: j['dosis'],
        pacienteEmail: j['pacienteEmail'],
        recordatorioId: j['recordatorioId'] as String?,
        fecha: DateTime.parse(j['fecha']),
        estado: _porNombre(EstadoToma.values, j['estado'], EstadoToma.tomada),
        programadaPara: j['programadaPara'] != null
            ? DateTime.parse(j['programadaPara'])
            : null,
        registradaPor: j['registradaPor'] as String?,
        tardia: j['tardia'] == true,
        nota: j['nota'] as String?,
      );
}

// ---------------------------------------------------------------------------
// Consentimiento
// ---------------------------------------------------------------------------

const String kVersionConsentimiento = '1.0';

class Consentimiento {
  final String id, usuarioEmail, version;
  final TipoConsentimiento tipo;
  final DateTime aceptadoEn;
  DateTime? revocadoEn;

  Consentimiento({
    required this.id,
    required this.usuarioEmail,
    required this.tipo,
    required this.version,
    required this.aceptadoEn,
    this.revocadoEn,
  });

  bool get vigente => revocadoEn == null;

  Map<String, dynamic> toJson() => {
        'id': id,
        'usuarioEmail': usuarioEmail,
        'tipo': tipo.name,
        'version': version,
        'aceptadoEn': aceptadoEn.toIso8601String(),
        'revocadoEn': revocadoEn?.toIso8601String(),
      };

  factory Consentimiento.fromJson(Map<String, dynamic> j) => Consentimiento(
        id: j['id'],
        usuarioEmail: j['usuarioEmail'],
        tipo: _porNombre(TipoConsentimiento.values, j['tipo'],
            TipoConsentimiento.tratamientoDatosSalud),
        version: j['version'] ?? kVersionConsentimiento,
        aceptadoEn: DateTime.parse(j['aceptadoEn']),
        revocadoEn:
            j['revocadoEn'] != null ? DateTime.parse(j['revocadoEn']) : null,
      );
}

// ---------------------------------------------------------------------------
// Configuración general (personal: Usuario 1 — 1 ConfiguracionGeneral)
// ---------------------------------------------------------------------------

const List<String> kZonasHorarias = [
  'Automática (zona del dispositivo)',
  'America/Mexico_City',
  'America/Monterrey',
  'America/Tijuana',
  'America/Cancun',
  'America/Hermosillo',
];

class ConfiguracionGeneral {
  int minutosPosposicion;
  int umbralExistenciasBajas;
  String zonaHoraria;
  Set<CanalNotificacion> canales;
  bool alertasTomasOmitidas;
  bool alertasExistenciasBajas;

  /// Las notificaciones no deben mostrar el nombre del medicamento en la
  /// pantalla bloqueada.
  bool ocultarMedicamentoEnBloqueo;

  /// Accesibilidad: factor de tamaño de texto (1.0 a 1.5) y alto contraste.
  double escalaTexto;
  bool altoContraste;

  /// Bloqueo con PIN: segundos en segundo plano antes de volver a pedirlo
  /// (0 = inmediato) y uso de biometría para desbloquear.
  int bloqueoSegundos;
  bool biometria;

  ConfiguracionGeneral({
    this.minutosPosposicion = 10,
    this.umbralExistenciasBajas = 5,
    this.zonaHoraria = 'Automática (zona del dispositivo)',
    Set<CanalNotificacion>? canales,
    this.alertasTomasOmitidas = true,
    this.alertasExistenciasBajas = true,
    this.ocultarMedicamentoEnBloqueo = true,
    this.escalaTexto = 1.0,
    this.altoContraste = false,
    this.bloqueoSegundos = 30,
    this.biometria = false,
  }) : canales = canales ?? {CanalNotificacion.enApp};

  Map<String, dynamic> toJson() => {
        'minutosPosposicion': minutosPosposicion,
        'umbralExistenciasBajas': umbralExistenciasBajas,
        'zonaHoraria': zonaHoraria,
        'canales': canales.map((c) => c.name).toList(),
        'alertasTomasOmitidas': alertasTomasOmitidas,
        'alertasExistenciasBajas': alertasExistenciasBajas,
        'ocultarMedicamentoEnBloqueo': ocultarMedicamentoEnBloqueo,
        'escalaTexto': escalaTexto,
        'altoContraste': altoContraste,
        'bloqueoSegundos': bloqueoSegundos,
        'biometria': biometria,
      };

  factory ConfiguracionGeneral.fromJson(Map<String, dynamic> j) =>
      ConfiguracionGeneral(
        minutosPosposicion: (j['minutosPosposicion'] as num?)?.toInt() ?? 10,
        umbralExistenciasBajas:
            (j['umbralExistenciasBajas'] as num?)?.toInt() ?? 5,
        zonaHoraria:
            (j['zonaHoraria'] as String?) ?? 'Automática (zona del dispositivo)',
        canales: {
          for (final n in (j['canales'] as List? ?? const ['enApp']))
            _porNombre(CanalNotificacion.values, n, CanalNotificacion.enApp),
        },
        alertasTomasOmitidas: j['alertasTomasOmitidas'] != false,
        alertasExistenciasBajas: j['alertasExistenciasBajas'] != false,
        ocultarMedicamentoEnBloqueo: j['ocultarMedicamentoEnBloqueo'] != false,
        escalaTexto: (j['escalaTexto'] as num?)?.toDouble() ?? 1.0,
        altoContraste: j['altoContraste'] == true,
        bloqueoSegundos: (j['bloqueoSegundos'] as num?)?.toInt() ?? 30,
        biometria: j['biometria'] == true,
      );
}

// ---------------------------------------------------------------------------
// Notificaciones (centro de notificaciones de la app)
// ---------------------------------------------------------------------------

enum TipoNotificacion { recordatorioToma, tomaOmitida, existenciasBajas, vinculo }

extension TipoNotificacionX on TipoNotificacion {
  String get label => switch (this) {
        TipoNotificacion.recordatorioToma => 'Recordatorio de toma',
        TipoNotificacion.tomaOmitida => 'Toma omitida',
        TipoNotificacion.existenciasBajas => 'Existencias',
        TipoNotificacion.vinculo => 'Vínculo de cuidado',
      };
}

enum EstadoNotificacion { enviada, leida }

extension EstadoNotificacionX on EstadoNotificacion {
  String get label => switch (this) {
        EstadoNotificacion.enviada => 'Sin leer',
        EstadoNotificacion.leida => 'Leída',
      };
}

/// Registro de un aviso dirigido a una persona: canal, fecha de envío, estado
/// y el elemento relacionado (toma/medicamento, existencia o vínculo).
class Notificacion {
  final String id, destinatarioEmail;
  final TipoNotificacion tipo;
  final CanalNotificacion canal;
  final DateTime fechaEnvio;
  EstadoNotificacion estado;
  final String titulo, cuerpo;

  /// 'medicamento' o 'vinculo', y el id del objeto relacionado.
  final String? referenciaTipo, referenciaId;

  /// Paciente al que se refiere el aviso (puede ser distinto del destinatario).
  final String? pacienteEmail;

  /// Evita crear dos veces el mismo aviso (por ejemplo, una dosis del día).
  final String? clave;

  Notificacion({
    required this.id,
    required this.destinatarioEmail,
    required this.tipo,
    required this.fechaEnvio,
    required this.titulo,
    required this.cuerpo,
    this.canal = CanalNotificacion.enApp,
    this.estado = EstadoNotificacion.enviada,
    this.referenciaTipo,
    this.referenciaId,
    this.pacienteEmail,
    this.clave,
  });

  bool get leida => estado == EstadoNotificacion.leida;

  Map<String, dynamic> toJson() => {
        'id': id,
        'destinatarioEmail': destinatarioEmail,
        'tipo': tipo.name,
        'canal': canal.name,
        'fechaEnvio': fechaEnvio.toIso8601String(),
        'estado': estado.name,
        'titulo': titulo,
        'cuerpo': cuerpo,
        'referenciaTipo': referenciaTipo,
        'referenciaId': referenciaId,
        'pacienteEmail': pacienteEmail,
        'clave': clave,
      };

  factory Notificacion.fromJson(Map<String, dynamic> j) => Notificacion(
        id: j['id'],
        destinatarioEmail: j['destinatarioEmail'],
        tipo: _porNombre(
            TipoNotificacion.values, j['tipo'], TipoNotificacion.recordatorioToma),
        canal: _porNombre(
            CanalNotificacion.values, j['canal'], CanalNotificacion.enApp),
        fechaEnvio: DateTime.parse(j['fechaEnvio']),
        estado: _porNombre(
            EstadoNotificacion.values, j['estado'], EstadoNotificacion.enviada),
        titulo: j['titulo'] ?? '',
        cuerpo: j['cuerpo'] ?? '',
        referenciaTipo: j['referenciaTipo'] as String?,
        referenciaId: j['referenciaId'] as String?,
        pacienteEmail: j['pacienteEmail'] as String?,
        clave: j['clave'] as String?,
      );
}

// ---------------------------------------------------------------------------
// Bitácora (solo se agrega; cada entrada encadena el hash de la anterior)
// ---------------------------------------------------------------------------

enum AccionBitacora {
  registro,
  inicioSesion,
  cierreSesion,
  cambioPassword,
  pinConfigurado,
  pinEliminado,
  perfilActualizado,
  consentimientoOtorgado,
  consentimientoRetirado,
  medicamentoCreado,
  medicamentoEditado,
  medicamentoArchivado,
  medicamentoEliminado,
  existenciaAjustada,
  recordatorioCreado,
  recordatorioEditado,
  recordatorioPausado,
  recordatorioReactivado,
  recordatorioEliminado,
  tomaRegistrada,
  tomaOmitida,
  tomaPospuesta,
  tomaCorregida,
  vinculoCreado,
  vinculoAceptado,
  vinculoRechazado,
  vinculoRevocado,
  permisosModificados,
  configuracionModificada,
  datosExportados,
  cuentaEliminada,
}

extension AccionBitacoraX on AccionBitacora {
  String get label => switch (this) {
        AccionBitacora.registro => 'Cuenta creada',
        AccionBitacora.inicioSesion => 'Inicio de sesión',
        AccionBitacora.cierreSesion => 'Cierre de sesión',
        AccionBitacora.cambioPassword => 'Cambio de contraseña',
        AccionBitacora.pinConfigurado => 'PIN de acceso configurado',
        AccionBitacora.pinEliminado => 'PIN de acceso eliminado',
        AccionBitacora.perfilActualizado => 'Perfil actualizado',
        AccionBitacora.consentimientoOtorgado => 'Consentimiento otorgado',
        AccionBitacora.consentimientoRetirado => 'Consentimiento retirado',
        AccionBitacora.medicamentoCreado => 'Medicamento creado',
        AccionBitacora.medicamentoEditado => 'Medicamento editado',
        AccionBitacora.medicamentoArchivado => 'Medicamento archivado',
        AccionBitacora.medicamentoEliminado => 'Medicamento eliminado',
        AccionBitacora.existenciaAjustada => 'Existencias ajustadas',
        AccionBitacora.recordatorioCreado => 'Recordatorio creado',
        AccionBitacora.recordatorioEditado => 'Recordatorio editado',
        AccionBitacora.recordatorioPausado => 'Recordatorio pausado',
        AccionBitacora.recordatorioReactivado => 'Recordatorio reactivado',
        AccionBitacora.recordatorioEliminado => 'Recordatorio eliminado',
        AccionBitacora.tomaRegistrada => 'Toma registrada',
        AccionBitacora.tomaOmitida => 'Toma omitida',
        AccionBitacora.tomaPospuesta => 'Toma pospuesta',
        AccionBitacora.tomaCorregida => 'Toma corregida',
        AccionBitacora.vinculoCreado => 'Invitación a cuidador',
        AccionBitacora.vinculoAceptado => 'Vínculo aceptado',
        AccionBitacora.vinculoRechazado => 'Vínculo rechazado',
        AccionBitacora.vinculoRevocado => 'Vínculo revocado',
        AccionBitacora.permisosModificados => 'Permisos modificados',
        AccionBitacora.configuracionModificada => 'Configuración modificada',
        AccionBitacora.datosExportados => 'Datos exportados',
        AccionBitacora.cuentaEliminada => 'Cuenta eliminada',
      };

  String get categoria => switch (this) {
        AccionBitacora.registro ||
        AccionBitacora.inicioSesion ||
        AccionBitacora.cierreSesion ||
        AccionBitacora.cambioPassword ||
        AccionBitacora.pinConfigurado ||
        AccionBitacora.pinEliminado ||
        AccionBitacora.perfilActualizado ||
        AccionBitacora.configuracionModificada =>
          'Cuenta',
        AccionBitacora.medicamentoCreado ||
        AccionBitacora.medicamentoEditado ||
        AccionBitacora.medicamentoArchivado ||
        AccionBitacora.medicamentoEliminado ||
        AccionBitacora.existenciaAjustada ||
        AccionBitacora.recordatorioCreado ||
        AccionBitacora.recordatorioEditado ||
        AccionBitacora.recordatorioPausado ||
        AccionBitacora.recordatorioReactivado ||
        AccionBitacora.recordatorioEliminado =>
          'Medicamentos',
        AccionBitacora.tomaRegistrada ||
        AccionBitacora.tomaOmitida ||
        AccionBitacora.tomaPospuesta ||
        AccionBitacora.tomaCorregida =>
          'Tomas',
        AccionBitacora.vinculoCreado ||
        AccionBitacora.vinculoAceptado ||
        AccionBitacora.vinculoRechazado ||
        AccionBitacora.vinculoRevocado ||
        AccionBitacora.permisosModificados =>
          'Cuidadores',
        AccionBitacora.consentimientoOtorgado ||
        AccionBitacora.consentimientoRetirado ||
        AccionBitacora.datosExportados ||
        AccionBitacora.cuentaEliminada =>
          'Privacidad y datos',
      };
}

const List<String> kCategoriasBitacora = [
  'Cuenta',
  'Medicamentos',
  'Tomas',
  'Cuidadores',
  'Privacidad y datos',
];

class EntradaBitacora {
  final String id;
  final DateTime fecha;

  /// Quién realizó la acción (correo) o `null` si el sistema la ejecutó.
  final String? actor;

  /// Paciente cuyos datos fueron afectados, si aplica.
  final String? paciente;
  final AccionBitacora accion;
  final String? tipoObjeto, objetoId, detalle;
  final String hashPrevio;
  final String hash;

  /// Cadena de hashes a la que pertenece: `actor#dispositivo#paciente`.
  /// Vacía en las entradas anteriores a la nube (cadena global antigua).
  final String cadena;

  /// Posición dentro de su cadena (1, 2, 3…). 0 en entradas antiguas.
  final int seq;

  /// Solo local: ya está guardada en el servidor. No entra al hash.
  bool sincronizada;

  EntradaBitacora({
    required this.id,
    required this.fecha,
    required this.accion,
    required this.hashPrevio,
    this.actor,
    this.paciente,
    this.tipoObjeto,
    this.objetoId,
    this.detalle,
    this.cadena = '',
    this.seq = 0,
    this.sincronizada = false,
    String? hash,
  }) : hash = hash ?? '';

  String _contenido() => [
        hashPrevio,
        id,
        fecha.toIso8601String(),
        actor ?? '',
        paciente ?? '',
        accion.name,
        tipoObjeto ?? '',
        objetoId ?? '',
        detalle ?? '',
        if (cadena.isNotEmpty) ...[cadena, '$seq'],
      ].join('|');

  String calcularHash() =>
      sha256.convert(utf8.encode(_contenido())).toString();

  /// Devuelve una copia con el hash calculado.
  EntradaBitacora sellar(String hashPrevioNuevo) => EntradaBitacora(
        id: id,
        fecha: fecha,
        actor: actor,
        paciente: paciente,
        accion: accion,
        tipoObjeto: tipoObjeto,
        objetoId: objetoId,
        detalle: detalle,
        hashPrevio: hashPrevioNuevo,
        cadena: cadena,
        seq: seq,
        sincronizada: sincronizada,
      )._conHash();

  EntradaBitacora _conHash() => EntradaBitacora(
        id: id,
        fecha: fecha,
        actor: actor,
        paciente: paciente,
        accion: accion,
        tipoObjeto: tipoObjeto,
        objetoId: objetoId,
        detalle: detalle,
        hashPrevio: hashPrevio,
        cadena: cadena,
        seq: seq,
        sincronizada: sincronizada,
        hash: calcularHash(),
      );

  /// Versión local (incluye el indicador de sincronización).
  Map<String, dynamic> toJson() => {
        'id': id,
        'fecha': fecha.toIso8601String(),
        'actor': actor,
        'paciente': paciente,
        'accion': accion.name,
        'tipoObjeto': tipoObjeto,
        'objetoId': objetoId,
        'detalle': detalle,
        'hashPrevio': hashPrevio,
        'hash': hash,
        'cadena': cadena,
        'seq': seq,
        'sincronizada': sincronizada,
      };

  /// Versión que se guarda en el servidor.
  Map<String, dynamic> toNube() => {...toJson()}..remove('sincronizada');

  factory EntradaBitacora.fromJson(Map<String, dynamic> j) => EntradaBitacora(
        id: j['id'],
        fecha: DateTime.parse(j['fecha']),
        actor: j['actor'] as String?,
        paciente: j['paciente'] as String?,
        accion: _porNombre(
            AccionBitacora.values, j['accion'], AccionBitacora.inicioSesion),
        tipoObjeto: j['tipoObjeto'] as String?,
        objetoId: j['objetoId'] as String?,
        detalle: j['detalle'] as String?,
        hashPrevio: (j['hashPrevio'] as String?) ?? '',
        hash: (j['hash'] as String?) ?? '',
        cadena: (j['cadena'] as String?) ?? '',
        seq: (j['seq'] as num?)?.toInt() ?? 0,
        sincronizada: j['sincronizada'] == true,
      );
}