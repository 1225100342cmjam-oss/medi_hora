import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseFirestore;
import 'package:firebase_auth/firebase_auth.dart'
    show EmailAuthProvider, FirebaseAuth, FirebaseAuthException;
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'alarm_scheduler.dart';
import 'biometria.dart';
import 'catalogo_medicamentos.dart';
import 'models.dart';
import 'secure_store.dart';
import 'security.dart';
import 'sync_service.dart';

bool mismoDia(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

/// Resumen del día de un paciente, limitado a lo que el vínculo autoriza.
/// Los campos son `null` cuando el cuidador no tiene permiso para verlos.
class ResumenPaciente {
  final int? totalMedicamentos, pendientesHoy, omitidasHoy, existenciasBajas;
  const ResumenPaciente({
    this.totalMedicamentos,
    this.pendientesHoy,
    this.omitidasHoy,
    this.existenciasBajas,
  });
}

/// Una toma programada para un día concreto (un recordatorio aplicado a una
/// fecha) junto con su estado calculado.
class DosisProgramada {
  final Recordatorio recordatorio;
  final Medicamento medicamento;
  final DateTime programada;

  /// pendiente, tomada u omitida (la posposición se consulta aparte).
  final EstadoToma estado;
  final Toma? toma;

  const DosisProgramada({
    required this.recordatorio,
    required this.medicamento,
    required this.programada,
    required this.estado,
    this.toma,
  });
}

class _Intentos {
  int fallos = 0;
  DateTime? bloqueadoHasta;
}

/// Manejo de estado: Provider (ChangeNotifier) + persistencia cifrada +
/// sincronización con Firebase.
class AppState extends ChangeNotifier {
  final SecureStore _store = SecureStore();

  /// Sincronización con el servidor. Se asigna en `main.dart` antes de `load()`.
  SyncService? sync;

  List<AppUser> users = [];
  List<Medicamento> meds = [];
  List<Cuidador> cuidadores = [];
  List<Toma> tomas = [];
  List<Recordatorio> recordatorios = [];
  List<Notificacion> notificaciones = [];
  List<Consentimiento> consentimientos = [];
  final Map<String, ConfiguracionGeneral> _configs = {};
  List<EntradaBitacora> _bitacora = [];

  /// Existencias del botiquín: id de medicamento -> unidades disponibles.
  Map<String, double> existencias = {};
  AppUser? current;

  /// Alarmas del sistema (notificaciones locales). `null` en pruebas o en
  /// plataformas sin soporte.
  AlarmaScheduler? alarmas;

  /// Biometría del dispositivo (huella o rostro) para desbloquear.
  ProveedorBiometria? biometria;

  /// `true` mientras la app está bloqueada y pide el PIN.
  bool bloqueada = false;
  final _Intentos _intentosPin = _Intentos();
  DateTime? _desbloqueadaEn;
  static const Duration _bloqueoPin = Duration(seconds: 30);

  /// Recordatorios pospuestos: id de medicamento -> hasta cuándo.
  final Map<String, DateTime> snoozeUntil = {};

  static const int _maxIntentos = 5;

  /// Minutos de tolerancia para considerar una toma "a tiempo".
  static const int toleranciaTomaMin = 60;

  /// Identifica este teléfono en la cadena de la bitácora.
  String _deviceId = '';

  int _seq = 0;
  String _id() => '${DateTime.now().microsecondsSinceEpoch}${_seq++}';

  // ---------- Persistencia ----------
  Future<void> load() async {
    await _migrarDesdePreferencias();

    var did = await _store.read('device_id');
    if (did == null || did.isEmpty) {
      did = _id();
      await _store.write('device_id', did);
    }
    _deviceId = did;

    Future<List<dynamic>> l(String k) async =>
        jsonDecode(await _store.read(k) ?? '[]') as List;

    // El rol de administrador ya no existe: esas cuentas (que no tenían datos
    // clínicos) se descartan junto con sus consentimientos.
    final crudos = await l('users');
    final admins = <String>{
      for (final e in crudos)
        if ((e as Map)['rol'] == 'admin') e['email'] as String,
    };
    users = crudos
        .where((e) => (e as Map)['rol'] != 'admin')
        .map((e) => AppUser.fromJson(e as Map<String, dynamic>))
        .toList();
    meds = (await l('meds')).map((e) => Medicamento.fromJson(e)).toList();
    cuidadores =
        (await l('cuidadores')).map((e) => Cuidador.fromJson(e)).toList();
    tomas = (await l('tomas')).map((e) => Toma.fromJson(e)).toList();
    recordatorios = (await l('recordatorios'))
        .map((e) => Recordatorio.fromJson(e))
        .toList();
    notificaciones = (await l('notificaciones'))
        .map((e) => Notificacion.fromJson(e as Map<String, dynamic>))
        .toList();
    consentimientos = (await l('consentimientos'))
        .map((e) => Consentimiento.fromJson(e))
        .toList();
    _bitacora =
        (await l('bitacora')).map((e) => EntradaBitacora.fromJson(e)).toList();

    final ex = jsonDecode(await _store.read('existencias') ?? '{}')
        as Map<String, dynamic>;
    existencias = ex.map((k, v) => MapEntry(k, (v as num).toDouble()));

    // Migración: medicinas antiguas con la caja guardada solo en `info`.
    final patronCaja =
        RegExp(r'^Tabletas por caja: (\d+)\s*$', multiLine: true);
    for (final m in meds) {
      if (existencias.containsKey(m.id)) continue;
      final r = patronCaja.firstMatch(m.info);
      if (r != null) existencias[m.id] = double.parse(r.group(1)!);
    }

    final cfg =
        jsonDecode(await _store.read('configs') ?? '{}') as Map<String, dynamic>;
    _configs
      ..clear()
      ..addAll(cfg.map((k, v) =>
          MapEntry(k, ConfiguracionGeneral.fromJson(v as Map<String, dynamic>))));

    final sn =
        jsonDecode(await _store.read('snooze') ?? '{}') as Map<String, dynamic>;
    snoozeUntil
      ..clear()
      ..addAll(sn.map((k, v) => MapEntry(k, DateTime.parse(v as String))));

    var migrado = false;
    if (admins.isNotEmpty) {
      consentimientos.removeWhere((c) => admins.contains(c.usuarioEmail));
      migrado = true;
    }

    // Migración v3: cada medicamento con un horario único recibe un
    // recordatorio diario equivalente. Solo se hace una vez para no recrear
    // recordatorios que la persona haya eliminado a propósito.
    if (await _store.read('schema') != '3') {
      for (final m in meds) {
        if (recordatorios.any((r) => r.medId == m.id)) continue;
        final hora = Recordatorio.normalizarHora(m.hora);
        if (hora == null) continue;
        recordatorios.add(Recordatorio(
          id: _id(),
          medId: m.id,
          pacienteEmail: m.pacienteEmail,
          hora: hora,
          creadoPor: m.creadoPor,
        ));
      }
      await _store.write('schema', '3');
      migrado = true;
    }

    // Migración: contraseñas guardadas en texto legible por versiones previas.
    for (final u in users) {
      final antigua = u.legacyPassword;
      if (antigua != null) {
        await _asignarPassword(u, antigua);
        u.legacyPassword = null;
        migrado = true;
      }
    }
    if (migrado) await _guardar();

    final session = await _store.read('session');
    for (final u in users) {
      if (u.email == session && u.estado == EstadoCuenta.activa) current = u;
    }
    // Con PIN configurado, la sesión restaurada arranca bloqueada.
    bloqueada = current != null && (current!.pinHash ?? '').isNotEmpty;

    // Sesión restaurada: reconecta la nube sin esperar (no retrasa el arranque).
    if (current != null &&
        FirebaseAuth.instance.currentUser?.email?.toLowerCase() ==
            current!.email) {
      iniciarNube();
    }
    _sincronizarVencidas();
  }

  /// Mueve los datos de SharedPreferences (sin cifrar) al almacén cifrado y
  /// borra los originales.
  Future<void> _migrarDesdePreferencias() async {
    if (await _store.read('schema') != null) return;
    final p = await SharedPreferences.getInstance();
    const claves = ['users', 'meds', 'cuidadores', 'tomas', 'existencias'];
    for (final k in claves) {
      final v = p.getString(k);
      if (v != null) await _store.write(k, v);
    }
    await _store.write('schema', '2');
    for (final k in [...claves, 'session']) {
      await p.remove(k);
    }
  }

  Future<void> _asignarPassword(AppUser u, String password) async {
    final sal = Seguridad.nuevaSal();
    u.passwordSalt = sal;
    u.passwordIter = Seguridad.iteraciones;
    u.passwordHash = await Seguridad.hash(password, sal, Seguridad.iteraciones);
  }

  Future<void> _guardando = Future.value();

  Future<void> _guardar() {
    _guardando = _guardando.then((_) async {
      String j(List<Map<String, dynamic>> l) => jsonEncode(l);
      await _store.write('users', j(users.map((e) => e.toJson()).toList()));
      await _store.write('meds', j(meds.map((e) => e.toJson()).toList()));
      await _store.write(
          'cuidadores', j(cuidadores.map((e) => e.toJson()).toList()));
      await _store.write('tomas', j(tomas.map((e) => e.toJson()).toList()));
      await _store.write(
          'recordatorios', j(recordatorios.map((e) => e.toJson()).toList()));
      await _store.write(
          'notificaciones', j(notificaciones.map((e) => e.toJson()).toList()));
      await _store.write('consentimientos',
          j(consentimientos.map((e) => e.toJson()).toList()));
      await _store.write(
          'bitacora', j(_bitacora.map((e) => e.toJson()).toList()));
      await _store.write('existencias', jsonEncode(existencias));
      await _store.write('configs',
          jsonEncode(_configs.map((k, v) => MapEntry(k, v.toJson()))));
      await _store.write(
          'snooze',
          jsonEncode(
              snoozeUntil.map((k, v) => MapEntry(k, v.toIso8601String()))));
      if (current == null) {
        await _store.delete('session');
      } else {
        await _store.write('session', current!.email);
      }
        }).catchError((Object e) {
      debugPrint('Error al guardar: $e');
    });
    return _guardando;
  }

  /// Espera a que terminen las escrituras pendientes (útil al cerrar la app
  /// o en pruebas).
  Future<void> esperarGuardado() => _guardando;

  void _changed() {
    _sincronizarVencidas();
    _guardar();
    notifyListeners();
    reprogramarAlarmas();
    sync?.empujar(_docsSincronizables(), _bitacoraPendiente());
  }

  // ---------- Sincronización con el servidor ----------
  Set<String> _pacientesSync() {
    final u = current;
    if (u == null) return {};
    return {
      if (u.rol == Rol.paciente) u.email,
      for (final c in cuidadores)
        if (c.cuidadorEmail == u.email && c.estado == EstadoVinculo.activo)
          c.pacienteEmail,
    };
  }

  /// Todo lo que este usuario puede escribir en el servidor, por ruta.
  Map<String, Map<String, dynamic>> _docsSincronizables() {
    final u = current;
    if (u == null) return {};
    final pac = _pacientesSync();
    final d = <String, Map<String, dynamic>>{};

    for (final m in meds.where((m) => pac.contains(m.pacienteEmail))) {
      d['patients/${m.pacienteEmail}/meds/${m.id}'] = m.toJson();
    }
    for (final r in recordatorios.where((r) => pac.contains(r.pacienteEmail))) {
      d['patients/${r.pacienteEmail}/recordatorios/${r.id}'] = r.toJson();
    }
    for (final t in tomas.where((t) => pac.contains(t.pacienteEmail))) {
      d['patients/${t.pacienteEmail}/tomas/${t.id}'] = t.toJson();
    }
    final dueno = {for (final m in meds) m.id: m.pacienteEmail};
    for (final e in existencias.entries) {
      final p = dueno[e.key];
      if (p != null && pac.contains(p)) {
        d['patients/$p/existencias/${e.key}'] = {
          'id': e.key,
          'cantidad': e.value,
        };
      }
    }
    if (u.rol == Rol.paciente) {
      d['patients/${u.email}/config/general'] = configDe(u.email).toJson();
      // Los cuidadores necesitan ver estos consentimientos para que sus
      // permisos locales se apliquen.
      for (final c in consentimientos.where((c) => c.usuarioEmail == u.email)) {
        d['patients/${u.email}/consentimientos/${c.id}'] = c.toJson();
      }
    }
    for (final c in cuidadores) {
      if (c.pacienteEmail == u.email || c.cuidadorEmail == u.email) {
        d['vinculos/${c.pacienteEmail}_${c.cuidadorEmail ?? c.id}'] =
            c.toJson();
      }
    }
    for (final n in notificaciones) {
      if (n.destinatarioEmail != u.email) {
        d['notificaciones/${n.id}'] = {...n.toJson(), 'creadaPor': u.email};
      }
    }
    return d;
  }

  /// Une cambios remotos a una lista local, por id.
  void _mezclar<T>(
    List<T> lista,
    String Function(T) idDe,
    List<Map<String, dynamic>> docs,
    List<Map<String, dynamic>> borrados,
    T Function(Map<String, dynamic>) desde,
  ) {
    final quitar = <String>{
      for (final d in docs) d['id'] as String,
      for (final b in borrados) b['id'] as String,
    };
    lista.removeWhere((x) => quitar.contains(idDe(x)));
    lista.addAll(docs.map(desde));
  }

  String? _rutaRemota(String col, String clave, Map<String, dynamic> d) =>
      switch (col) {
        'meds' || 'recordatorios' || 'tomas' || 'existencias' ||
        'consentimientos' =>
          'patients/$clave/$col/${d['id']}',
        'config' => 'patients/$clave/config/general',
        'vinculos_paciente' || 'vinculos_cuidador' =>
          'vinculos/${d['pacienteEmail']}_${d['cuidadorEmail'] ?? d['id']}',
        _ => null,
      };

  /// Cambios que llegaron del servidor. No vuelven a subirse.
  void aplicarRemoto(
    String col,
    String clave,
    List<Map<String, dynamic>> docs, {
    List<Map<String, dynamic>> borrados = const [],
  }) {
    final yo = current?.email;
    switch (col) {
      case 'meds':
        _mezclar(meds, (m) => m.id, docs, borrados, Medicamento.fromJson);
      case 'recordatorios':
        _mezclar(
            recordatorios, (r) => r.id, docs, borrados, Recordatorio.fromJson);
      case 'tomas':
        _mezclar(tomas, (t) => t.id, docs, borrados, Toma.fromJson);
      case 'consentimientos':
        _mezclar(consentimientos, (c) => c.id, docs, borrados,
            Consentimiento.fromJson);
      case 'existencias':
        for (final b in borrados) {
          existencias.remove(b['id']);
        }
        for (final x in docs) {
          existencias[x['id'] as String] = (x['cantidad'] as num).toDouble();
        }
      case 'config':
        if (docs.isNotEmpty) {
          _configs[clave] = ConfiguracionGeneral.fromJson(docs.first);
        }
      case 'vinculos_paciente':
      case 'vinculos_cuidador':
        _mezclar(cuidadores, (c) => c.id, docs, borrados, Cuidador.fromJson);
      case 'bitacora':
        // Las entradas son inmutables: solo se agregan las que faltan.
        final porId = {for (final e in _bitacora) e.id: e};
        for (final x in docs) {
          final existente = porId[x['id']];
          if (existente != null) {
            existente.sincronizada = true;
          } else {
            _bitacora.add(
                EntradaBitacora.fromJson({...x, 'sincronizada': true}));
          }
        }
      case 'notificaciones':
        final ids = notificaciones.map((n) => n.id).toSet();
        for (final x in docs) {
          if (!ids.contains(x['id'])) {
            notificaciones.add(Notificacion.fromJson(x));
          }
        }
    }
    if (yo == null) return;

    // Solo se marca como sincronizado lo que vino del servidor; los cambios
    // locales pendientes se siguen subiendo.
    final locales = _docsSincronizables();
    for (final d in docs) {
      final ruta = _rutaRemota(col, clave, d);
      final json = ruta == null ? null : locales[ruta];
      if (ruta != null && json != null) sync?.marcar(ruta, json);
    }
    for (final b in borrados) {
      final ruta = _rutaRemota(col, clave, b);
      if (ruta != null) sync?.olvidar(ruta);
    }

    _guardar();
    sync?.reconciliar(_pacientesSync());
    notifyListeners();
    reprogramarAlarmas();
  }

  /// Conecta la nube: listeners, subida inicial y token de push. Solo si el
  /// correo está verificado. Se llama tras iniciar sesión y al restaurarla.
  Future<void> iniciarNube() async {
    final u = current;
    final s = sync;
    if (u == null || s == null) return;
    try {
      final fu = FirebaseAuth.instance.currentUser;
      if (fu == null || fu.email?.toLowerCase() != u.email) return;
      try {
        await fu.reload(); // sin internet se usa el estado guardado
      } catch (_) {}
      if (FirebaseAuth.instance.currentUser?.emailVerified != true) return;

      s.iniciar(u.email, bitacora: u.rol == Rol.paciente);
      s.reconciliar(_pacientesSync());
      s.empujar(_docsSincronizables(), _bitacoraPendiente()); // sube lo pendiente
      await s.registrarToken(u.email,
          alPrimerPlano: (t, c) => alarmas?.avisarAhora(t, c));
      await s.publicarPreferencias(u.email,
          ocultar: configDe(u.email).ocultarMedicamentoEnBloqueo);
    } catch (e) {
      debugPrint('iniciarNube: $e');
    }
  }

  /// Para un botón "Ya verifiqué mi correo". Devuelve `true` si ya quedó
  /// verificado y la sincronización arrancó.
  Future<bool> comprobarVerificacion() async {
    try {
      await FirebaseAuth.instance.currentUser?.reload();
    } catch (_) {
      return false;
    }
    final ok = FirebaseAuth.instance.currentUser?.emailVerified == true;
    if (ok) await iniciarNube();
    return ok;
  }

  // ---------- Alarmas del sistema ----------
  Future<void> _programando = Future.value();

  /// Recalcula y reemplaza las alarmas programadas. Se llama tras cada
  /// cambio de datos y al abrir o reanudar la app. Se serializa para que dos
  /// llamadas seguidas no se mezclen.
  Future<void> reprogramarAlarmas() {
    final s = alarmas;
    if (s == null) return Future.value();
    _programando = _programando
        .then((_) => s.reprogramar(planDeAlarmas()))
        .catchError((Object _) {});
    return _programando;
  }

  /// Alarmas que corresponden al paciente con sesión: sus tomas pendientes de
  /// los próximos [dias] días y las posposiciones vigentes. El sistema limita
  /// las notificaciones pendientes (iOS: 64), por eso se corta en [maximo].
  List<AlarmaPlan> planDeAlarmas({
    DateTime? ahora,
    int dias = 7,
    int maximo = 60,
  }) {
    final u = current;
    if (u == null || u.rol != Rol.paciente) return const [];
    final cfg = configDe(u.email);
    if (!cfg.canales.contains(CanalNotificacion.enApp)) return const [];

    final t0 = ahora ?? DateTime.now();
    final items = <({DateTime cuando, Medicamento med})>[];
    for (final m in meds.where((m) => m.activo && m.pacienteEmail == u.email)) {
      for (var i = 0; i < dias; i++) {
        final dia = DateTime(t0.year, t0.month, t0.day + i);
        for (final d in dosisDelDia(m, dia)) {
          if (d.estado != EstadoToma.pendiente) continue;
          if (!d.programada.isAfter(t0)) continue;
          items.add((cuando: d.programada, med: m));
        }
      }
      final s = snoozeUntil[m.id];
      if (s != null && s.isAfter(t0)) items.add((cuando: s, med: m));
    }
    items.sort((a, b) => a.cuando.compareTo(b.cuando));

    final discreto = cfg.ocultarMedicamentoEnBloqueo;
    return [
      for (var i = 0; i < items.length && i < maximo; i++)
        AlarmaPlan(
          id: i + 1,
          cuando: items[i].cuando,
          titulo: discreto ? 'MediHora' : 'Hora de tu medicamento',
          cuerpo: discreto
              ? 'Es hora de tu medicación.'
              : '${items[i].med.nombre} · ${items[i].med.dosis}',
          payload: 'toma:${items[i].med.id}',
        ),
    ];
  }

  // ---------- Bitácora ----------
  /// Lista de solo lectura. No existe ninguna operación para editarla.
  List<EntradaBitacora> get bitacoraCompleta => List.unmodifiable(_bitacora);

  /// Registra una acción. Cada combinación actor + dispositivo + paciente
  /// forma su propia cadena de hashes, así que dos teléfonos nunca escriben
  /// en la misma cadena y no hay bifurcaciones.
  void _log(
    AccionBitacora accion, {
    String? paciente,
    String? tipoObjeto,
    String? objetoId,
    String? detalle,
    String? actor,
    bool usarActor = true,
  }) {
    final quien = usarActor ? (actor ?? current?.email) : null;
    final cadena = '${quien ?? 'sistema'}#$_deviceId#${paciente ?? '-'}';

    EntradaBitacora? ultima;
    for (var i = _bitacora.length - 1; i >= 0; i--) {
      if (_bitacora[i].cadena == cadena) {
        ultima = _bitacora[i];
        break;
      }
    }
    final previo = ultima?.hash ?? '';
    final base = EntradaBitacora(
      id: _id(),
      fecha: DateTime.now(),
      actor: quien,
      paciente: paciente,
      accion: accion,
      tipoObjeto: tipoObjeto,
      objetoId: objetoId,
      detalle: detalle,
      hashPrevio: previo,
      cadena: cadena,
      seq: (ultima?.seq ?? 0) + 1,
    );
    _bitacora.add(base.sellar(previo));
  }

  /// Recalcula solo la cadena antigua (anterior a la nube) tras una
  /// eliminación de datos legítima (derecho de supresión). Las cadenas nuevas
  /// se retiran completas, así que siguen siendo válidas.
  void _resellarBitacora() {
    var previo = '';
    final nueva = <EntradaBitacora>[];
    for (final e in _bitacora) {
      if (e.cadena.isEmpty) {
        final s = e.sellar(previo);
        nueva.add(s);
        previo = s.hash;
      } else {
        nueva.add(e);
      }
    }
    _bitacora = nueva;
  }

  /// `true` si ninguna entrada fue alterada o retirada de su cadena.
  bool get bitacoraIntegra {
    final cadenas = <String, List<EntradaBitacora>>{};
    for (final e in _bitacora) {
      (cadenas[e.cadena] ??= []).add(e);
    }
    for (final c in cadenas.entries) {
      final nueva = c.key.isNotEmpty;
      final l = c.value;
      if (nueva) l.sort((a, b) => a.seq.compareTo(b.seq));
      var previo = '';
      var esperada = 1;
      for (final e in l) {
        if (e.hashPrevio != previo || e.calcularHash() != e.hash) return false;
        if (nueva && e.seq != esperada++) return false;
        previo = e.hash;
      }
    }
    return true;
  }

  /// El paciente consulta su actividad. El cuidador no.
  List<EntradaBitacora> get miBitacora {
    final u = current;
    if (u == null || u.rol != Rol.paciente) return const [];
    final l = _bitacora
        .where((e) => e.paciente == u.email || e.actor == u.email)
        .toList();
    l.sort((a, b) => b.fecha.compareTo(a.fecha));
    return l;
  }

  /// Entradas propias que todavía no están en el servidor. Las anteriores a la
  /// nube (cadena vacía) se quedan solo en el teléfono.
  List<BitacoraPendiente> _bitacoraPendiente() {
    final u = current;
    if (u == null) return const [];
    return [
      for (final e in _bitacora)
        if (!e.sincronizada && e.cadena.isNotEmpty && e.actor == u.email)
          (
            ruta: e.paciente != null
                ? 'patients/${e.paciente}/bitacora/${e.id}'
                : 'users/${u.email}/bitacora/${e.id}',
            json: e.toNube(),
            id: e.id,
            cadena: e.cadena,
          ),
    ];
  }

  /// Lo llama [SyncService] cuando una entrada ya quedó en el servidor.
  void bitacoraSubida(String id) {
    for (final e in _bitacora) {
      if (e.id == id) {
        e.sincronizada = true;
        return;
      }
    }
  }

  /// Guarda en el teléfono sin notificar a la interfaz.
  void persistir() => _guardar();

  // ---------- Permisos ----------
  AppUser? usuarioPorEmail(String email) {
    for (final u in users) {
      if (u.email == email) return u;
    }
    return null;
  }

  Consentimiento? _consentimientoVigente(String email, TipoConsentimiento t) {
    for (final c in consentimientos.reversed) {
      if (c.usuarioEmail == email && c.tipo == t && c.vigente) return c;
    }
    return null;
  }

  bool tieneConsentimiento(String email, TipoConsentimiento t) =>
      _consentimientoVigente(email, t) != null;

  /// Vínculo activo del usuario actual con un paciente. Exige que el paciente
  /// mantenga vigente su consentimiento para compartir información.
  Cuidador? _vinculoActivoCon(String pacienteEmail) {
    final u = current;
    if (u == null) return null;
    if (!tieneConsentimiento(
        pacienteEmail, TipoConsentimiento.compartirConCuidadores)) {
      return null;
    }
    for (final c in cuidadores) {
      if (c.pacienteEmail == pacienteEmail &&
          c.cuidadorEmail == u.email &&
          c.estado == EstadoVinculo.activo) {
        return c;
      }
    }
    return null;
  }

  /// Dueño de los datos o cuidador con el permiso expreso.
  bool tienePermiso(String pacienteEmail, Permiso permiso) {
    final u = current;
    if (u == null) return false;
    if (u.email == pacienteEmail) return true;
    return _vinculoActivoCon(pacienteEmail)?.permisos.contains(permiso) ??
        false;
  }

  void _exigir(String pacienteEmail, Permiso permiso) {
    if (!tienePermiso(pacienteEmail, permiso)) {
      throw StateError('Acción no autorizada para este paciente.');
    }
  }

  bool puedeEditarMed(Medicamento m) =>
      tienePermiso(m.pacienteEmail, Permiso.editarMedicamentos);

  bool puedeRegistrarToma(Medicamento m) =>
      tienePermiso(m.pacienteEmail, Permiso.registrarTomas);

  // ---------- Cuenta ----------
  String _mensajeEstado(EstadoCuenta e) => switch (e) {
        EstadoCuenta.inactiva =>
          'Tu cuenta está inactiva y no puede iniciar sesión.',
        EstadoCuenta.suspendida =>
          'Tu cuenta está suspendida y no puede iniciar sesión.',
        EstadoCuenta.activa => '',
      };

  /// Solo datos de perfil. Nunca hashes ni PIN.
  Map<String, dynamic> _perfilNube(AppUser u) => {
        'nombre': u.nombre,
        'email': u.email,
        'telefono': u.telefono,
        'fechaNacimiento': u.fechaNacimiento.toIso8601String(),
        'rol': u.rol.name,
        'estado': u.estado.name,
      };

  Future<String?> register({
    required String nombre,
    required DateTime fechaNacimiento,
    required String email,
    String? telefono,
    required String pass,
    required Rol rol,
    required bool consentimientoSalud,
    required bool consentimientoCompartir,
  }) async {
    email = email.trim().toLowerCase();
    if (!consentimientoSalud) {
      return 'Necesitamos tu consentimiento para tratar tus datos de salud.';
    }
    final errPass = Seguridad.validarPassword(pass);
    if (errPass != null) return errPass;
    if (users.any((u) => u.email == email)) {
      return 'Ese correo ya está registrado';
    }

    final u = AppUser(
      nombre: nombre.trim(),
      email: email,
      telefono: (telefono ?? '').trim().isEmpty ? null : telefono!.trim(),
      fechaNacimiento: fechaNacimiento,
      rol: rol,
    );

    // --- Cuenta en la nube ---
    try {
      final cred = await FirebaseAuth.instance
          .createUserWithEmailAndPassword(email: email, password: pass);
      await cred.user?.sendEmailVerification();
    } on FirebaseAuthException catch (e) {
      return switch (e.code) {
        'email-already-in-use' => 'Ese correo ya está registrado',
        'network-request-failed' =>
          'No se pudo conectar con el servidor. Revisa tu internet.',
        _ => 'No se pudo crear la cuenta (${e.code})',
      };
    } catch (_) {
      return 'No se pudo conectar con el servidor. Revisa tu internet.';
    }
    try {
      await FirebaseFirestore.instance.doc('users/$email').set(_perfilNube(u));
    } catch (_) {
      // Se vuelve a publicar en el siguiente inicio de sesión.
    }

    await _asignarPassword(u, pass);
    users.add(u);

    final ahora = DateTime.now();
    consentimientos.add(Consentimiento(
      id: _id(),
      usuarioEmail: email,
      tipo: TipoConsentimiento.tratamientoDatosSalud,
      version: kVersionConsentimiento,
      aceptadoEn: ahora,
    ));
    if (consentimientoCompartir) {
      consentimientos.add(Consentimiento(
        id: _id(),
        usuarioEmail: email,
        tipo: TipoConsentimiento.compartirConCuidadores,
        version: kVersionConsentimiento,
        aceptadoEn: ahora,
      ));
    }

    current = u;
    bloqueada = false;
    _log(AccionBitacora.registro,
        paciente: rol == Rol.paciente ? email : null,
        tipoObjeto: 'usuario',
        objetoId: email);
    _log(AccionBitacora.consentimientoOtorgado,
        paciente: rol == Rol.paciente ? email : null,
        detalle: TipoConsentimiento.tratamientoDatosSalud.label);
    if (consentimientoCompartir) {
      _log(AccionBitacora.consentimientoOtorgado,
          paciente: rol == Rol.paciente ? email : null,
          detalle: TipoConsentimiento.compartirConCuidadores.label);
    }
    _changed();
    return null;
  }

  Future<String?> login(String email, String pass) async {
    email = email.trim().toLowerCase();
    final auth = FirebaseAuth.instance;

    try {
      final cred =
          await auth.signInWithEmailAndPassword(email: email, password: pass);
      if (cred.user?.emailVerified != true) {
        await cred.user?.sendEmailVerification();
        await auth.signOut();
        return 'Verifica tu correo (te reenviamos el enlace) y vuelve a entrar.';
      }
    } on FirebaseAuthException catch (e) {
      // Cuentas creadas antes de la nube: si la contraseña coincide con la
      // local, se crea la cuenta en Firebase.
      if ((e.code == 'user-not-found' || e.code == 'invalid-credential') &&
          await _verificarLocal(email, pass)) {
        return _migrarCuentaLocal(email, pass);
      }
      return switch (e.code) {
        'wrong-password' || 'invalid-credential' || 'user-not-found' =>
          'Correo o contraseña incorrectos',
        'too-many-requests' => 'Demasiados intentos. Intenta más tarde.',
        'network-request-failed' => 'Sin conexión. Revisa tu internet.',
        _ => 'No se pudo iniciar sesión (${e.code})',
      };
    } catch (_) {
      return 'No se pudo conectar. Revisa tu internet.';
    }

    AppUser? u;
    for (final x in users) {
      if (x.email == email) u = x;
    }
    // Teléfono nuevo: reconstruye el perfil desde la nube.
    if (u == null) {
      try {
        final perfil =
            await FirebaseFirestore.instance.doc('users/$email').get();
        if (perfil.exists) {
          u = AppUser.fromJson(perfil.data()!);
          users.add(u);
        }
      } catch (_) {
        return 'No se pudo cargar tu perfil. Revisa tu internet.';
      }
    }
    if (u == null) return 'No se encontró tu perfil.';
    if (u.estado != EstadoCuenta.activa) return _mensajeEstado(u.estado);

    current = u;
    bloqueada = false;
    _log(AccionBitacora.inicioSesion,
        paciente: u.rol == Rol.paciente ? u.email : null);
    _changed();
    await iniciarNube();
    return null;
  }

  Future<bool> _verificarLocal(String email, String pass) async {
    AppUser? u;
    for (final x in users) {
      if (x.email == email) u = x;
    }
    if (u == null || u.passwordHash.isEmpty) return false;
    final calculado =
        await Seguridad.hash(pass, u.passwordSalt, u.passwordIter);
    return Seguridad.iguales(calculado, u.passwordHash);
  }

  /// Puente para cuentas que existían solo en el teléfono.
  Future<String?> _migrarCuentaLocal(String email, String pass) async {
    try {
      final cred = await FirebaseAuth.instance
          .createUserWithEmailAndPassword(email: email, password: pass);
      await cred.user?.sendEmailVerification();
      final u = users.firstWhere((x) => x.email == email);
      try {
        await FirebaseFirestore.instance
            .doc('users/$email')
            .set(_perfilNube(u));
      } catch (_) {}
      await FirebaseAuth.instance.signOut();
      return 'Pasamos tu cuenta a la nube. Te enviamos un correo: '
          'confírmalo y vuelve a entrar.';
    } catch (_) {
      return 'Correo o contraseña incorrectos';
    }
  }

  void logout() {
    if (current != null) {
      _log(AccionBitacora.cierreSesion,
          paciente: current!.rol == Rol.paciente ? current!.email : null);
    }
    final email = current?.email;
    sync?.detener();
    if (email != null) {
      // Primero se retira el token y después se cierra la sesión de Firebase.
      (sync?.quitarToken(email) ?? Future.value())
          .whenComplete(() => FirebaseAuth.instance.signOut());
    } else {
      FirebaseAuth.instance.signOut();
    }
    current = null;
    bloqueada = false;
    _changed();
  }

  /// Confirma la contraseña contra Firebase (la local no existe en un
  /// teléfono nuevo).
  Future<bool> _reautenticar(String pass) async {
    final fu = FirebaseAuth.instance.currentUser;
    if (fu == null || fu.email == null) return false;
    try {
      await fu.reauthenticateWithCredential(
          EmailAuthProvider.credential(email: fu.email!, password: pass));
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<String?> cambiarPassword(String actual, String nueva) async {
    final u = current;
    if (u == null) return 'No hay una sesión activa.';
    if (!await _reautenticar(actual)) {
      return 'La contraseña actual no es correcta';
    }
    final err = Seguridad.validarPassword(nueva);
    if (err != null) return err;
    try {
      await FirebaseAuth.instance.currentUser?.updatePassword(nueva);
    } on FirebaseAuthException catch (e) {
      return 'No se pudo cambiar la contraseña (${e.code})';
    } catch (_) {
      return 'No se pudo conectar. Revisa tu internet.';
    }
    await _asignarPassword(u, nueva);
    _log(AccionBitacora.cambioPassword,
        paciente: u.rol == Rol.paciente ? u.email : null);
    _changed();
    return null;
  }

  void actualizarPerfil({
    required String nombre,
    required DateTime fechaNacimiento,
    String? telefono,
  }) {
    final u = current;
    if (u == null) return;
    u.nombre = nombre.trim();
    u.fechaNacimiento = fechaNacimiento;
    u.fechaNacimientoEstimada = false;
    u.telefono = (telefono ?? '').trim().isEmpty ? null : telefono!.trim();
    _log(AccionBitacora.perfilActualizado,
        paciente: u.rol == Rol.paciente ? u.email : null);
    _changed();
  }

  // ---------- Notificaciones ----------
  void _notificar({
    required String destinatario,
    required TipoNotificacion tipo,
    required String titulo,
    required String cuerpo,
    String? refTipo,
    String? refId,
    String? paciente,
    String? clave,
    DateTime? fecha,
    EstadoNotificacion estado = EstadoNotificacion.enviada,
  }) {
    if (clave != null &&
        notificaciones
            .any((n) => n.clave == clave && n.destinatarioEmail == destinatario)) {
      return;
    }
    notificaciones.add(Notificacion(
      id: _id(),
      destinatarioEmail: destinatario,
      tipo: tipo,
      fechaEnvio: fecha ?? DateTime.now(),
      titulo: titulo,
      cuerpo: cuerpo,
      referenciaTipo: refTipo,
      referenciaId: refId,
      pacienteEmail: paciente,
      clave: clave,
      estado: estado,
    ));
    if (notificaciones.length > 400) {
      notificaciones.sort((a, b) => a.fechaEnvio.compareTo(b.fechaEnvio));
      notificaciones.removeRange(0, notificaciones.length - 300);
    }
  }

  /// Notificaciones del usuario actual, de la más reciente a la más antigua.
  List<Notificacion> get misNotificaciones {
    final u = current;
    if (u == null) return const [];
    final l =
        notificaciones.where((n) => n.destinatarioEmail == u.email).toList();
    l.sort((a, b) => b.fechaEnvio.compareTo(a.fechaEnvio));
    return l;
  }

  int get noLeidas => misNotificaciones.where((n) => !n.leida).length;

  void marcarLeida(Notificacion n) {
    if (n.leida) return;
    n.estado = EstadoNotificacion.leida;
    _guardar();
    notifyListeners();
  }

  void marcarTodasLeidas() {
    for (final n in misNotificaciones) {
      n.estado = EstadoNotificacion.leida;
    }
    _guardar();
    notifyListeners();
  }

  /// Genera los registros de las tomas de hoy cuya hora ya pasó (la alarma
  /// del sistema ya sonó) y actualiza la lista. Se llama al abrir o reanudar
  /// la app y al abrir el centro de notificaciones.
  void refrescarNotificaciones() {
    _sincronizarVencidas();
    _guardar();
    notifyListeners();
  }

  void _sincronizarVencidas() {
    final u = current;
    if (u == null || u.rol != Rol.paciente) return;
    if (!configDe(u.email).canales.contains(CanalNotificacion.enApp)) return;
    final ahora = DateTime.now();
    for (final m in meds.where((m) => m.activo && m.pacienteEmail == u.email)) {
      for (final d in dosisDelDia(m, ahora)) {
        if (d.programada.isAfter(ahora)) continue;
        _notificar(
          destinatario: u.email,
          tipo: TipoNotificacion.recordatorioToma,
          titulo: 'Hora de tu medicamento',
          cuerpo: '${m.nombre} · ${m.dosis} a las ${d.recordatorio.hora}',
          refTipo: 'medicamento',
          refId: m.id,
          paciente: u.email,
          clave:
              'dosis:${d.recordatorio.id}:${ahora.year}-${ahora.month}-${ahora.day}',
          fecha: d.programada,
          estado: d.estado == EstadoToma.pendiente
              ? EstadoNotificacion.enviada
              : EstadoNotificacion.leida,
        );
      }
    }
  }

  /// Cuidadores con vínculo activo que pueden recibir alertas de [paciente]
  /// y tienen el [permiso] indicado.
  List<String> _cuidadoresConAlerta(String paciente, Permiso permiso) {
    if (!tieneConsentimiento(
        paciente, TipoConsentimiento.compartirConCuidadores)) {
      return const [];
    }
    return [
      for (final c in cuidadores)
        if (c.pacienteEmail == paciente &&
            c.estado == EstadoVinculo.activo &&
            c.cuidadorEmail != null &&
            c.permisos.contains(Permiso.recibirAlertas) &&
            c.permisos.contains(permiso))
          c.cuidadorEmail!,
    ];
  }

  /// Avisa cuando la existencia pasa a "baja" o "agotada". El paciente y los
  /// cuidadores con permiso reciben el registro; la notificación del sistema
  /// se muestra solo a quien tiene la sesión abierta.
  void _alertaExistencias(Medicamento m, EstadoExistencia antes) {
    if (!existencias.containsKey(m.id)) return;
    final ahora = estadoExistencia(m);
    if (ahora == EstadoExistencia.normal || ahora == antes) return;

    final cfg = configDe(m.pacienteEmail);
    if (!cfg.alertasExistenciasBajas) return;

    final agotado = ahora == EstadoExistencia.agotado;
    final titulo = agotado ? 'Medicamento agotado' : 'Existencias bajas';
    final cuerpo = agotado
        ? '${m.nombre} se agotó. Revisa tu botiquín.'
        : 'Quedan ${formatoUnidades(existenciaDe(m.id))} unidades de ${m.nombre}.';

    final destinatarios = <String>{
      m.pacienteEmail,
      ..._cuidadoresConAlerta(m.pacienteEmail, Permiso.consultarExistencias),
    };
    for (final d in destinatarios) {
      _notificar(
        destinatario: d,
        tipo: TipoNotificacion.existenciasBajas,
        titulo: titulo,
        cuerpo: cuerpo,
        refTipo: 'medicamento',
        refId: m.id,
        paciente: m.pacienteEmail,
      );
    }

    final u = current;
    if (u != null && destinatarios.contains(u.email)) {
      final discreto = configDe(u.email).ocultarMedicamentoEnBloqueo;
      alarmas?.avisarAhora(
        discreto ? 'MediHora' : titulo,
        discreto ? 'Revisa tus existencias de medicación.' : cuerpo,
        payload: 'stock:${m.id}',
      );
    }
  }

  void _alertaOmitida(Medicamento m) {
    final cfg = configDe(m.pacienteEmail);
    if (!cfg.alertasTomasOmitidas) return;
    final destinatarios = <String>{
      m.pacienteEmail,
      ..._cuidadoresConAlerta(m.pacienteEmail, Permiso.consultarTomas),
    };
    for (final d in destinatarios) {
      _notificar(
        destinatario: d,
        tipo: TipoNotificacion.tomaOmitida,
        titulo: 'Toma omitida',
        cuerpo: d == m.pacienteEmail
            ? 'Marcaste como omitida una toma de ${m.nombre}.'
            : '${nombreDe(m.pacienteEmail)} omitió una toma de ${m.nombre}.',
        refTipo: 'medicamento',
        refId: m.id,
        paciente: m.pacienteEmail,
      );
    }
  }

  // ---------- PIN de acceso ----------
  bool get tienePin => (current?.pinHash ?? '').isNotEmpty;

  static String? validarPin(String pin) => RegExp(r'^\d{4,6}$').hasMatch(pin)
      ? null
      : 'El PIN debe tener de 4 a 6 dígitos.';

  Future<bool> _pinCorrecto(AppUser u, String pin) async {
    if ((u.pinHash ?? '').isEmpty || (u.pinSalt ?? '').isEmpty) return false;
    final h = await Seguridad.hash(pin, u.pinSalt!, u.pinIter);
    return Seguridad.iguales(h, u.pinHash!);
  }

  /// Crea o cambia el PIN. Si ya existe, exige el PIN actual.
  Future<String?> configurarPin(String pin, {String? pinActual}) async {
    final u = current;
    if (u == null) return 'No hay una sesión activa.';
    final err = validarPin(pin);
    if (err != null) return err;
    if (tienePin) {
      if (pinActual == null || !await _pinCorrecto(u, pinActual)) {
        return 'El PIN actual no es correcto.';
      }
    }
    final sal = Seguridad.nuevaSal();
    u.pinSalt = sal;
    u.pinIter = Seguridad.iteraciones;
    u.pinHash = await Seguridad.hash(pin, sal, u.pinIter);
    _log(AccionBitacora.pinConfigurado,
        paciente: u.rol == Rol.paciente ? u.email : null);
    _changed();
    return null;
  }

  Future<String?> quitarPin(String pinActual) async {
    final u = current;
    if (u == null || !tienePin) return null;
    if (!await _pinCorrecto(u, pinActual)) return 'El PIN actual no es correcto.';
    u.pinHash = null;
    u.pinSalt = null;
    u.pinIter = 0;
    final cfg = configDe(u.email);
    if (cfg.biometria) {
      cfg.biometria = false;
      _configs[u.email] = cfg;
    }
    bloqueada = false;
    _log(AccionBitacora.pinEliminado,
        paciente: u.rol == Rol.paciente ? u.email : null);
    _changed();
    return null;
  }

  /// Desbloquea con el PIN. Tras 5 intentos fallidos espera 30 segundos.
  Future<String?> desbloquearConPin(String pin) async {
    final u = current;
    if (u == null || !tienePin) {
      bloqueada = false;
      notifyListeners();
      return null;
    }
    final hasta = _intentosPin.bloqueadoHasta;
    if (hasta != null && DateTime.now().isBefore(hasta)) {
      final seg = hasta.difference(DateTime.now()).inSeconds + 1;
      return 'Demasiados intentos. Espera $seg segundos.';
    }
    if (await _pinCorrecto(u, pin)) {
      _intentosPin
        ..fallos = 0
        ..bloqueadoHasta = null;
      bloqueada = false;
      _desbloqueadaEn = DateTime.now();
      notifyListeners();
      return null;
    }
    _intentosPin.fallos++;
    if (_intentosPin.fallos >= _maxIntentos) {
      _intentosPin
        ..fallos = 0
        ..bloqueadoHasta = DateTime.now().add(_bloqueoPin);
      return 'Demasiados intentos. Espera ${_bloqueoPin.inSeconds} segundos.';
    }
    return 'PIN incorrecto.';
  }

  /// Bloquea la app (si hay PIN) y pide el PIN al volver.
  void bloquear() {
    // Tras desbloquear, el diálogo biométrico del sistema puede pausar la app
    // un instante: se ignora el bloqueo durante unos segundos.
    final reciente = _desbloqueadaEn != null &&
        DateTime.now().difference(_desbloqueadaEn!).inSeconds < 5;
    if (current != null && tienePin && !bloqueada && !reciente) {
      bloqueada = true;
      notifyListeners();
    }
  }

  Future<bool> biometriaDisponible() async =>
      await biometria?.disponible() ?? false;

  /// Comprueba la biometría al activarla en Ajustes (no cambia el bloqueo).
  Future<bool> intentarBiometriaPrueba() async =>
      await biometria?.autenticar('Confirma tu huella o rostro') ?? false;

  /// Intenta desbloquear con huella o rostro (solo si está activada y hay PIN
  /// de respaldo).
  Future<bool> intentarBiometria(String motivo) async {
    if (!tienePin || !config.biometria) return false;
    final ok = await biometria?.autenticar(motivo) ?? false;
    if (ok) {
      bloqueada = false;
      _desbloqueadaEn = DateTime.now();
      notifyListeners();
    }
    return ok;
  }

  // ---------- Consentimientos ----------
  bool get tieneConsentimientoSalud =>
      current != null &&
      tieneConsentimiento(
          current!.email, TipoConsentimiento.tratamientoDatosSalud);

  List<Consentimiento> get misConsentimientos {
    final u = current;
    if (u == null) return const [];
    final l = consentimientos.where((c) => c.usuarioEmail == u.email).toList();
    l.sort((a, b) => b.aceptadoEn.compareTo(a.aceptadoEn));
    return l;
  }

  void otorgarConsentimiento(TipoConsentimiento tipo) {
    final u = current;
    if (u == null || tieneConsentimiento(u.email, tipo)) return;
    consentimientos.add(Consentimiento(
      id: _id(),
      usuarioEmail: u.email,
      tipo: tipo,
      version: kVersionConsentimiento,
      aceptadoEn: DateTime.now(),
    ));
    _log(AccionBitacora.consentimientoOtorgado,
        paciente: u.rol == Rol.paciente ? u.email : null, detalle: tipo.label);
    _changed();
  }

  /// Retirar el consentimiento de compartir revoca todos los vínculos activos.
  void retirarConsentimientoCompartir() {
    final u = current;
    if (u == null) return;
    final c =
        _consentimientoVigente(u.email, TipoConsentimiento.compartirConCuidadores);
    if (c == null) return;
    c.revocadoEn = DateTime.now();
    for (final v in cuidadores) {
      if (v.pacienteEmail == u.email &&
          (v.estado == EstadoVinculo.activo ||
              v.estado == EstadoVinculo.pendiente)) {
        v.estado = EstadoVinculo.revocado;
        v.fechaRevocacion = DateTime.now();
      }
    }
    _log(AccionBitacora.consentimientoRetirado,
        paciente: u.email, detalle: TipoConsentimiento.compartirConCuidadores.label);
    _changed();
  }

  // ---------- Configuración general ----------
  ConfiguracionGeneral configDe(String email) =>
      _configs[email] ?? ConfiguracionGeneral();

  ConfiguracionGeneral get config =>
      current == null ? ConfiguracionGeneral() : configDe(current!.email);

  int umbralDe(Medicamento m) =>
      configDe(m.pacienteEmail).umbralExistenciasBajas;

  void guardarConfig(ConfiguracionGeneral nueva) {
    final u = current;
    if (u == null) return;
    _configs[u.email] = nueva;
    _log(AccionBitacora.configuracionModificada,
        paciente: u.rol == Rol.paciente ? u.email : null);
    _changed();
    sync?.publicarPreferencias(u.email,
        ocultar: nueva.ocultarMedicamentoEnBloqueo);
  }

  // ---------- Consultas ----------
  /// Pacientes con vínculo activo hacia el cuidador actual.
  List<AppUser> get pacientesVinculados {
    final u = current;
    if (u == null) return const [];
    final emails = <String>{
      for (final c in cuidadores)
        if (c.cuidadorEmail == u.email &&
            c.estado == EstadoVinculo.activo &&
            tieneConsentimiento(
                c.pacienteEmail, TipoConsentimiento.compartirConCuidadores))
          c.pacienteEmail,
    };
    return users.where((x) => emails.contains(x.email)).toList();
  }

  /// Pacientes para los que el usuario actual puede crear medicamentos.
  List<AppUser> get pacientesEditables => pacientesVinculados
      .where((p) => tienePermiso(p.email, Permiso.editarMedicamentos))
      .toList();

  /// El paciente ve lo suyo; el cuidador solo lo autorizado.
  List<Medicamento> get visibleMeds {
    final u = current;
    if (u == null) return [];
    final l = meds
        .where((m) =>
            m.activo && tienePermiso(m.pacienteEmail, Permiso.consultarTomas))
        .toList();
    l.sort((a, b) => a.hora.compareTo(b.hora));
    return l;
  }

  /// Medicamentos cuyas existencias puede ver el usuario actual.
  List<Medicamento> get medsConExistencias => visibleMeds
      .where((m) => tienePermiso(m.pacienteEmail, Permiso.consultarExistencias))
      .toList();

  List<Medicamento> medsDe(String email) {
    if (!tienePermiso(email, Permiso.consultarTomas)) return [];
    final l = meds.where((m) => m.pacienteEmail == email && m.activo).toList();
    l.sort((a, b) => a.hora.compareTo(b.hora));
    return l;
  }

  List<Cuidador> get misCuidadores =>
      cuidadores.where((c) => c.pacienteEmail == current?.email).toList()
        ..sort((a, b) => b.fechaInicio.compareTo(a.fechaInicio));

  /// Invitaciones que el cuidador actual todavía no responde.
  List<Cuidador> get invitacionesPendientes => cuidadores
      .where((c) =>
          c.cuidadorEmail == current?.email &&
          c.estado == EstadoVinculo.pendiente)
      .toList();

  String nombreDe(String email) => usuarioPorEmail(email)?.nombre ?? email;

  // ---------- Agenda de tomas ----------
  /// Dosis programadas de [m] para [dia], con su estado. Una toma se asocia a
  /// su recordatorio; las tomas antiguas (sin recordatorio) cubren las dosis
  /// pendientes en orden de hora.
  List<DosisProgramada> dosisDelDia(Medicamento m, DateTime dia) {
    final recs = recordatorios
        .where((r) => r.medId == m.id && r.aplicaEn(dia))
        .toList()
      ..sort((a, b) => a.minutosDelDia.compareTo(b.minutosDelDia));
    if (recs.isEmpty) return const [];

    final delDia = tomas
        .where((t) => t.medId == m.id && mismoDia(t.fecha, dia))
        .toList()
      ..sort((a, b) => a.fecha.compareTo(b.fecha));

    final directas = <String, Toma>{};
    for (final r in recs) {
      Toma? elegida;
      for (final t in delDia) {
        if (t.recordatorioId != r.id) continue;
        if (t.estado == EstadoToma.tomada) {
          elegida = t;
          break;
        }
        if (t.estado == EstadoToma.omitida) elegida ??= t;
      }
      if (elegida != null) directas[r.id] = elegida;
    }

    final libres = delDia.where((t) => t.recordatorioId == null).toList();
    final res = <DosisProgramada>[];
    for (final r in recs) {
      Toma? t = directas[r.id];
      if (t == null || t.estado != EstadoToma.tomada) {
        final i = libres.indexWhere((x) => x.estado == EstadoToma.tomada);
        if (i >= 0) {
          t = libres.removeAt(i);
        } else if (t == null) {
          final j = libres.indexWhere((x) => x.estado == EstadoToma.omitida);
          if (j >= 0) t = libres.removeAt(j);
        }
      }
      final p = r.hora.split(':');
      res.add(DosisProgramada(
        recordatorio: r,
        medicamento: m,
        programada: DateTime(dia.year, dia.month, dia.day,
            int.tryParse(p.first) ?? 0, int.tryParse(p.last) ?? 0),
        estado: t?.estado ?? EstadoToma.pendiente,
        toma: t,
      ));
    }
    return res;
  }

  DosisProgramada? _masCercana(Iterable<DosisProgramada> l, DateTime ahora) {
    DosisProgramada? mejor;
    var dif = 0;
    for (final d in l) {
      final x = d.programada.difference(ahora).inMinutes.abs();
      if (mejor == null || x < dif) {
        mejor = d;
        dif = x;
      }
    }
    return mejor;
  }

  /// `true` cuando ya no queda ninguna toma de hoy por registrar. Sin
  /// horarios programados hoy, `true` si hay una toma registrada hoy.
  bool tomadoHoy(Medicamento m) {
    final hoy = DateTime.now();
    final d = dosisDelDia(m, hoy);
    if (d.isNotEmpty) return d.every((x) => x.estado == EstadoToma.tomada);
    return tomas.any((t) =>
        t.medId == m.id &&
        t.estado == EstadoToma.tomada &&
        mismoDia(t.fecha, hoy));
  }

  bool omitidoHoy(Medicamento m) {
    final hoy = DateTime.now();
    final d = dosisDelDia(m, hoy);
    if (d.isNotEmpty) return d.any((x) => x.estado == EstadoToma.omitida);
    return tomas.any((t) =>
        t.medId == m.id &&
        t.estado == EstadoToma.omitida &&
        mismoDia(t.fecha, hoy));
  }

  /// Estado de hoy calculado; no se edita directamente.
  EstadoToma estadoHoy(Medicamento m) {
    if (tomadoHoy(m)) return EstadoToma.tomada;
    final d = dosisDelDia(m, DateTime.now());
    if (d.any((x) => x.estado == EstadoToma.pendiente)) {
      final s = snoozeUntil[m.id];
      if (s != null && s.isAfter(DateTime.now())) return EstadoToma.pospuesta;
      return EstadoToma.pendiente;
    }
    if (omitidoHoy(m)) return EstadoToma.omitida;
    return EstadoToma.pendiente;
  }

  /// Número de tomas de hoy que siguen pendientes.
  int pendientesHoy(String email) {
    final hoy = DateTime.now();
    var n = 0;
    for (final m in medsDe(email)) {
      n += dosisDelDia(m, hoy)
          .where((d) => d.estado == EstadoToma.pendiente)
          .length;
    }
    return n;
  }

  /// Tomas programadas y tomadas hoy entre los medicamentos visibles.
  ({int programadas, int tomadas}) get progresoHoy {
    final hoy = DateTime.now();
    var p = 0, t = 0;
    for (final m in visibleMeds) {
      final d = dosisDelDia(m, hoy);
      p += d.length;
      t += d.where((x) => x.estado == EstadoToma.tomada).length;
    }
    return (programadas: p, tomadas: t);
  }

  /// Horas (HH:mm) de los recordatorios activos de un medicamento.
  List<String> horasActivasDe(Medicamento m) {
    final l = recordatorios
        .where((r) => r.medId == m.id && r.activo)
        .map((r) => r.hora)
        .toSet()
        .toList()
      ..sort();
    return l;
  }

  /// Texto de los horarios de un medicamento, p. ej. "08:00 · 20:00".
  String horariosDe(Medicamento m) {
    final l = horasActivasDe(m);
    return l.isEmpty ? 'Sin horario' : l.join(' · ');
  }

  int get tomasHoy => tomas
      .where((t) =>
          t.estado == EstadoToma.tomada && mismoDia(t.fecha, DateTime.now()))
      .length;

  EstadoExistencia estadoExistencia(Medicamento m) {
    final n = existenciaDe(m.id);
    if (n <= 0) return EstadoExistencia.agotado;
    if (n <= umbralDe(m)) return EstadoExistencia.bajo;
    return EstadoExistencia.normal;
  }

  ResumenPaciente resumenDe(String email) {
    final verTomas = tienePermiso(email, Permiso.consultarTomas);
    final verExist = tienePermiso(email, Permiso.consultarExistencias);
    final lista = meds.where((m) => m.pacienteEmail == email && m.activo);
    final hoy = DateTime.now();
    return ResumenPaciente(
      totalMedicamentos: verTomas ? lista.length : null,
      pendientesHoy: verTomas
          ? lista.fold<int>(
              0,
              (n, m) =>
                  n +
                  dosisDelDia(m, hoy)
                      .where((d) => d.estado == EstadoToma.pendiente)
                      .length)
          : null,
      omitidasHoy: verTomas
          ? tomas
              .where((t) =>
                  t.pacienteEmail == email &&
                  t.estado == EstadoToma.omitida &&
                  mismoDia(t.fecha, hoy))
              .length
          : null,
      existenciasBajas: verExist
          ? lista
              .where((m) =>
                  existencias.containsKey(m.id) &&
                  estadoExistencia(m) != EstadoExistencia.normal)
              .length
          : null,
    );
  }

  /// Tomas del día que el usuario actual puede consultar.
  List<Toma> tomasDelDia(DateTime f) {
    final l = tomas
        .where((t) =>
            mismoDia(t.fecha, f) &&
            tienePermiso(t.pacienteEmail, Permiso.consultarTomas))
        .toList();
    l.sort((a, b) => a.fecha.compareTo(b.fecha));
    return l;
  }

  /// Número de tomas por día de los últimos [n] días (para la gráfica).
  List<int> conteoUltimosDias(int n) {
    final hoy = DateTime.now();
    return [
      for (var i = n - 1; i >= 0; i--)
        tomasDelDia(DateTime(hoy.year, hoy.month, hoy.day - i))
            .where((t) => t.estado == EstadoToma.tomada)
            .length,
    ];
  }

  /// Días consecutivos con al menos una toma registrada como tomada.
  /// Se calcula desde el historial; no se edita.
  int racha(String email) {
    if (!tienePermiso(email, Permiso.consultarTomas)) return 0;
    final dias = tomas
        .where((t) => t.pacienteEmail == email && t.estado == EstadoToma.tomada)
        .map((t) => DateTime(t.fecha.year, t.fecha.month, t.fecha.day))
        .toSet();
    final n0 = DateTime.now();
    var d = DateTime(n0.year, n0.month, n0.day);
    if (!dias.contains(d)) d = DateTime(d.year, d.month, d.day - 1);
    var n = 0;
    while (dias.contains(d)) {
      n++;
      d = DateTime(d.year, d.month, d.day - 1);
    }
    return n;
  }

  // ---------- Medicinas ----------
  Medicamento? _medPorId(String id) {
    for (final m in meds) {
      if (m.id == id) return m;
    }
    return null;
  }

  /// Mantiene `Medicamento.hora` como el horario activo más temprano.
  void _sincronizarHora(Medicamento m) {
    final l = recordatorios.where((r) => r.medId == m.id).toList()
      ..sort((a, b) => a.minutosDelDia.compareTo(b.minutosDelDia));
    if (l.isEmpty) return;
    final act = l.where((r) => r.activo);
    m.hora = (act.isNotEmpty ? act.first : l.first).hora;
  }

  /// Devuelve la medicina activa del mismo paciente con el mismo nombre
  /// (unificando alias) y la misma presentación, o null si no hay duplicado.
  Medicamento? medicamentoDuplicado(
      String pacienteEmail, String nombre, String dosis,
      {String? ignorarId}) {
    final n = claveMedicamento(nombre);
    final d = normalizarTexto(dosis);
    for (final m in meds) {
      if (m.id == ignorarId || !m.activo || m.pacienteEmail != pacienteEmail) {
        continue;
      }
      if (claveMedicamento(m.nombre) == n && normalizarTexto(m.dosis) == d) {
        return m;
      }
    }
    return null;
  }

  void addMed(String nombre, String dosis, String hora, String info,
      String pacienteEmail,
      {double cantidadPorToma = 1, double? tabletasCaja}) {
    _exigir(pacienteEmail, Permiso.editarMedicamentos);
    if (medicamentoDuplicado(pacienteEmail, nombre, dosis) != null) {
      throw StateError('Medicamento duplicado');
    }
    final horaNorm = Recordatorio.normalizarHora(hora);
    final m = Medicamento(
      id: _id(),
      nombre: nombre.trim(),
      dosis: dosis.trim(),
      hora: horaNorm ?? hora,
      info: info.trim(),
      pacienteEmail: pacienteEmail,
      cantidadPorToma:
          cantidadPorToma <= 0 ? 1.0 : redondearUnidades(cantidadPorToma),
      creadoPor: current!.email,
    );
    meds.add(m);

    // Las existencias del botiquín arrancan con las tabletas de la caja.
    if (tabletasCaja != null && tabletasCaja > 0) {
      existencias[m.id] = redondearUnidades(tabletasCaja);
      _log(AccionBitacora.existenciaAjustada,
          paciente: pacienteEmail,
          tipoObjeto: 'medicamento',
          objetoId: m.id,
          detalle: '0 → ${formatoUnidades(tabletasCaja)} unidades (caja nueva)');
    }

    if (horaNorm != null) {
      recordatorios.add(Recordatorio(
        id: _id(),
        medId: m.id,
        pacienteEmail: pacienteEmail,
        hora: horaNorm,
        creadoPor: current!.email,
      ));
    }
    _log(AccionBitacora.medicamentoCreado,
        paciente: pacienteEmail,
        tipoObjeto: 'medicamento',
        objetoId: m.id,
        detalle: m.nombre);
    _changed();
  }

  void updateMed(Medicamento m, String nombre, String dosis, String hora,
      String info,
      {double? tabletasCaja}) {
    _exigir(m.pacienteEmail, Permiso.editarMedicamentos);
    m.nombre = nombre.trim();
    m.dosis = dosis.trim();
    m.info = info.trim();

    // Si aún no tiene existencias en el botiquín, se inicializan con la caja.
    // Si ya las tiene no se tocan, para no borrar lo consumido.
    if (!existencias.containsKey(m.id) &&
        tabletasCaja != null &&
        tabletasCaja > 0) {
      existencias[m.id] = redondearUnidades(tabletasCaja);
    }

    // La hora del formulario solo edita el horario cuando el medicamento
    // tiene un único recordatorio; con varios se gestionan en Recordatorios.
    final horaNorm = Recordatorio.normalizarHora(hora);
    final propios = recordatorios.where((r) => r.medId == m.id).toList();
    if (horaNorm != null && propios.length == 1) {
      propios.first.hora = horaNorm;
      propios.first.actualizadoPor = current!.email;
    }
    if (propios.length <= 1 && horaNorm != null) m.hora = horaNorm;
    _sincronizarHora(m);

    m.actualizadoPor = current!.email;
    m.actualizadoEn = DateTime.now();
    snoozeUntil.remove(m.id);
    _log(AccionBitacora.medicamentoEditado,
        paciente: m.pacienteEmail,
        tipoObjeto: 'medicamento',
        objetoId: m.id,
        detalle: m.nombre);
    _changed();
  }

  /// `true` si el medicamento tiene más de un recordatorio.
  bool tieneVariosHorarios(Medicamento m) =>
      recordatorios.where((r) => r.medId == m.id).length > 1;

  void updateCantidadPorToma(Medicamento m, double cantidad) {
    _exigir(m.pacienteEmail, Permiso.editarMedicamentos);
    m.cantidadPorToma = cantidad <= 0 ? 1.0 : redondearUnidades(cantidad);
    m.actualizadoPor = current!.email;
    m.actualizadoEn = DateTime.now();
    _changed();
  }

  /// Si el medicamento tiene tomas registradas se archiva en lugar de
  /// eliminarse. Devuelve `true` cuando fue archivado.
  bool deleteMed(Medicamento m) {
    _exigir(m.pacienteEmail, Permiso.editarMedicamentos);
    final tieneTomas = tomas.any((t) => t.medId == m.id);
    if (tieneTomas) {
      m.activo = false;
      m.actualizadoPor = current!.email;
      m.actualizadoEn = DateTime.now();
      snoozeUntil.remove(m.id);
      _log(AccionBitacora.medicamentoArchivado,
          paciente: m.pacienteEmail,
          tipoObjeto: 'medicamento',
          objetoId: m.id,
          detalle: m.nombre);
    } else {
      meds.removeWhere((e) => e.id == m.id);
      recordatorios.removeWhere((r) => r.medId == m.id);
      existencias.remove(m.id);
      snoozeUntil.remove(m.id);
      _log(AccionBitacora.medicamentoEliminado,
          paciente: m.pacienteEmail,
          tipoObjeto: 'medicamento',
          objetoId: m.id,
          detalle: m.nombre);
    }
    _changed();
    return tieneTomas;
  }

  // ---------- Recordatorios ----------
  /// Recordatorios de un medicamento (requiere permiso de consulta).
  List<Recordatorio> recordatoriosDe(Medicamento m) {
    if (!tienePermiso(m.pacienteEmail, Permiso.consultarTomas)) return [];
    return recordatorios.where((r) => r.medId == m.id).toList()
      ..sort((a, b) => a.minutosDelDia.compareTo(b.minutosDelDia));
  }

  /// Aviso (no bloqueante) cuando la zona elegida en Configuración General
  /// no es la automática: hoy los horarios usan la zona del dispositivo.
  String? avisoZonaHoraria(String pacienteEmail) {
    final z = configDe(pacienteEmail).zonaHoraria;
    if (z == kZonasHorarias.first) return null;
    return 'En Configuración general elegiste $z, pero los recordatorios se '
        'programan con la zona del dispositivo (${DateTime.now().timeZoneName}). '
        'Revisa que coincidan, sobre todo si viajas o cambia el horario de '
        'verano.';
  }

  /// Valida un recordatorio antes de guardarlo. Devuelve el motivo del error
  /// o `null` si es válido.
  String? validarRecordatorio({
    required Medicamento med,
    required String hora,
    required Set<DiaSemana> dias,
    required DateTime inicio,
    DateTime? fin,
    required bool activo,
    String? excluirId,
  }) {
    final h = Recordatorio.normalizarHora(hora);
    if (h == null) return 'Escribe una hora válida (formato 24 h, HH:mm).';
    if (dias.isEmpty) return 'Selecciona al menos un día de la semana.';
    final i = soloFecha(inicio);
    if (fin != null && soloFecha(fin).isBefore(i)) {
      return 'La fecha de fin no puede ser anterior a la de inicio.';
    }
    if (activo) {
      for (final o in recordatorios) {
        if (o.medId != med.id || o.id == excluirId || !o.activo) continue;
        if (o.hora != h) continue;
        if (o.dias.intersection(dias).isEmpty) continue;
        final oFin = o.fechaFin;
        final traslapa = (fin == null || !o.fechaInicio.isAfter(soloFecha(fin))) &&
            (oFin == null || !soloFecha(oFin).isBefore(i));
        if (traslapa) {
          return 'Ya existe un recordatorio activo de este medicamento a las '
              '$h en esos días.';
        }
      }
    }
    return null;
  }

  String? addRecordatorio(
    Medicamento med, {
    required String hora,
    required Set<DiaSemana> dias,
    required DateTime inicio,
    DateTime? fin,
  }) {
    if (!tienePermiso(med.pacienteEmail, Permiso.editarMedicamentos)) {
      return 'No tienes permiso para editar los recordatorios de este paciente.';
    }
    final err = validarRecordatorio(
        med: med, hora: hora, dias: dias, inicio: inicio, fin: fin, activo: true);
    if (err != null) return err;
    final r = Recordatorio(
      id: _id(),
      medId: med.id,
      pacienteEmail: med.pacienteEmail,
      hora: Recordatorio.normalizarHora(hora)!,
      dias: {...dias},
      fechaInicio: inicio,
      fechaFin: fin == null ? null : soloFecha(fin),
      creadoPor: current!.email,
    );
    recordatorios.add(r);
    _sincronizarHora(med);
    _log(AccionBitacora.recordatorioCreado,
        paciente: med.pacienteEmail,
        tipoObjeto: 'recordatorio',
        objetoId: r.id,
        detalle: '${med.nombre} · ${r.hora}');
    _changed();
    return null;
  }

  String? updateRecordatorio(
    Recordatorio r, {
    required String hora,
    required Set<DiaSemana> dias,
    required DateTime inicio,
    DateTime? fin,
  }) {
    final med = _medPorId(r.medId);
    if (med == null) return 'Medicamento no encontrado.';
    if (!tienePermiso(r.pacienteEmail, Permiso.editarMedicamentos)) {
      return 'No tienes permiso para editar los recordatorios de este paciente.';
    }
    final err = validarRecordatorio(
        med: med,
        hora: hora,
        dias: dias,
        inicio: inicio,
        fin: fin,
        activo: r.activo,
        excluirId: r.id);
    if (err != null) return err;
    r.hora = Recordatorio.normalizarHora(hora)!;
    r.dias = {...dias};
    r.fechaInicio = soloFecha(inicio);
    r.fechaFin = fin == null ? null : soloFecha(fin);
    r.actualizadoPor = current!.email;
    snoozeUntil.remove(med.id);
    _sincronizarHora(med);
    _log(AccionBitacora.recordatorioEditado,
        paciente: r.pacienteEmail,
        tipoObjeto: 'recordatorio',
        objetoId: r.id,
        detalle: '${med.nombre} · ${r.hora}');
    _changed();
    return null;
  }

  /// Pausa o reactiva un recordatorio. Reactivar vuelve a validar duplicados.
  String? cambiarActivoRecordatorio(Recordatorio r, bool activo) {
    final med = _medPorId(r.medId);
    if (med == null) return 'Medicamento no encontrado.';
    if (!tienePermiso(r.pacienteEmail, Permiso.editarMedicamentos)) {
      return 'No tienes permiso para editar los recordatorios de este paciente.';
    }
    if (activo) {
      final err = validarRecordatorio(
          med: med,
          hora: r.hora,
          dias: r.dias,
          inicio: r.fechaInicio,
          fin: r.fechaFin,
          activo: true,
          excluirId: r.id);
      if (err != null) return err;
    }
    r.activo = activo;
    r.actualizadoPor = current!.email;
    snoozeUntil.remove(med.id);
    _sincronizarHora(med);
    _log(
        activo
            ? AccionBitacora.recordatorioReactivado
            : AccionBitacora.recordatorioPausado,
        paciente: r.pacienteEmail,
        tipoObjeto: 'recordatorio',
        objetoId: r.id,
        detalle: '${med.nombre} · ${r.hora}');
    _changed();
    return null;
  }

  /// Elimina el recordatorio; si ya tiene tomas registradas solo se pausa
  /// para conservar el historial. Devuelve `true` cuando fue pausado.
  bool eliminarRecordatorio(Recordatorio r) {
    _exigir(r.pacienteEmail, Permiso.editarMedicamentos);
    final med = _medPorId(r.medId);
    final tieneTomas = tomas.any((t) => t.recordatorioId == r.id);
    if (tieneTomas) {
      r.activo = false;
      r.actualizadoPor = current!.email;
    } else {
      recordatorios.removeWhere((x) => x.id == r.id);
    }
    if (med != null) {
      snoozeUntil.remove(med.id);
      _sincronizarHora(med);
    }
    _log(
        tieneTomas
            ? AccionBitacora.recordatorioPausado
            : AccionBitacora.recordatorioEliminado,
        paciente: r.pacienteEmail,
        tipoObjeto: 'recordatorio',
        objetoId: r.id,
        detalle: '${med?.nombre ?? ''} · ${r.hora}');
    _changed();
    return tieneTomas;
  }

  // ---------- Tomas ----------
  /// Registra la toma programada más cercana a este momento (una sola vez por
  /// toma) y devuelve la racha. Descuenta de la existencia las unidades
  /// definidas en `cantidadPorToma`. No sugiere dosis ni compensaciones.
  int marcarTomado(Medicamento m) {
    _exigir(m.pacienteEmail, Permiso.registrarTomas);
    final ahora = DateTime.now();
    final dosis = dosisDelDia(m, ahora);

    DosisProgramada? objetivo;
    if (dosis.isNotEmpty) {
      // Primero las pendientes; si no hay, una omitida se registra tarde.
      objetivo = _masCercana(
              dosis.where((d) => d.estado == EstadoToma.pendiente), ahora) ??
          _masCercana(
              dosis.where((d) => d.estado == EstadoToma.omitida), ahora);
      if (objetivo == null) {
        // Todas las tomas de hoy ya están registradas: no se duplican.
        snoozeUntil.remove(m.id);
        return racha(m.pacienteEmail);
      }
    } else if (tomadoHoy(m)) {
      return racha(m.pacienteEmail);
    }

    final programada = objetivo?.programada;
    final tardia = programada != null &&
        ahora.difference(programada).inMinutes > toleranciaTomaMin;

    tomas.add(Toma(
      id: _id(),
      medId: m.id,
      nombre: m.nombre,
      dosis: m.dosis,
      pacienteEmail: m.pacienteEmail,
      recordatorioId: objetivo?.recordatorio.id,
      fecha: ahora,
      estado: EstadoToma.tomada,
      programadaPara: programada,
      registradaPor: current!.email,
      tardia: tardia,
    ));

    final estadoAntes = estadoExistencia(m);
    if (existencias.containsKey(m.id)) {
      final nuevo = redondearUnidades(existencias[m.id]! - m.cantidadPorToma);
      existencias[m.id] = nuevo < 0 ? 0.0 : nuevo;
    }
    _alertaExistencias(m, estadoAntes);

    snoozeUntil.remove(m.id);
    _log(AccionBitacora.tomaRegistrada,
        paciente: m.pacienteEmail,
        tipoObjeto: 'medicamento',
        objetoId: m.id,
        detalle: tardia ? 'Registrada con retraso' : 'Registrada a tiempo');
    _changed();
    return racha(m.pacienteEmail);
  }

  /// Corrección: retira la última toma registrada hoy. Requiere permiso y
  /// queda en bitácora.
  void desmarcar(Medicamento m) {
    _exigir(m.pacienteEmail, Permiso.registrarTomas);
    final hoy = DateTime.now();
    final candidatas = tomas
        .where((t) =>
            t.medId == m.id &&
            t.estado == EstadoToma.tomada &&
            mismoDia(t.fecha, hoy))
        .toList()
      ..sort((a, b) => b.fecha.compareTo(a.fecha));
    if (candidatas.isEmpty) return;

    final quitar = candidatas.first;
    tomas.removeWhere((t) => t.id == quitar.id);
    if (existencias.containsKey(m.id)) {
      existencias[m.id] =
          redondearUnidades(existencias[m.id]! + m.cantidadPorToma);
    }
    _log(AccionBitacora.tomaCorregida,
        paciente: m.pacienteEmail,
        tipoObjeto: 'medicamento',
        objetoId: m.id,
        detalle: 'Toma de hoy retirada del historial');
    _changed();
  }

  /// Marca como omitida la toma pendiente más cercana de hoy, con una nota
  /// opcional.
  String? marcarOmitido(Medicamento m, {String? nota}) {
    _exigir(m.pacienteEmail, Permiso.registrarTomas);
    final ahora = DateTime.now();
    final dosis = dosisDelDia(m, ahora);
    if (dosis.isEmpty) {
      return 'Hoy no hay tomas programadas para este medicamento.';
    }
    final objetivo = _masCercana(
        dosis.where((d) => d.estado == EstadoToma.pendiente), ahora);
    if (objetivo == null) {
      return dosis.every((d) => d.estado == EstadoToma.tomada)
          ? 'Las tomas de hoy ya fueron registradas.'
          : 'Las tomas pendientes de hoy ya fueron marcadas como omitidas.';
    }
    tomas.add(Toma(
      id: _id(),
      medId: m.id,
      nombre: m.nombre,
      dosis: m.dosis,
      pacienteEmail: m.pacienteEmail,
      recordatorioId: objetivo.recordatorio.id,
      fecha: ahora,
      estado: EstadoToma.omitida,
      programadaPara: objetivo.programada,
      registradaPor: current!.email,
      nota: (nota ?? '').trim().isEmpty ? null : nota!.trim(),
    ));
    snoozeUntil.remove(m.id);
    _alertaOmitida(m);
    _log(AccionBitacora.tomaOmitida,
        paciente: m.pacienteEmail, tipoObjeto: 'medicamento', objetoId: m.id);
    _changed();
    return null;
  }

  /// Pospone el recordatorio los minutos definidos en Configuración General.
  void posponer(Medicamento m) {
    _exigir(m.pacienteEmail, Permiso.registrarTomas);
    final minutos = configDe(m.pacienteEmail).minutosPosposicion;
    snoozeUntil[m.id] = DateTime.now().add(Duration(minutes: minutos));
    _log(AccionBitacora.tomaPospuesta,
        paciente: m.pacienteEmail,
        tipoObjeto: 'medicamento',
        objetoId: m.id,
        detalle: '$minutos minutos');
    _changed();
  }

  // ---------- Botiquín ----------
  double existenciaDe(String medId) => existencias[medId] ?? 0.0;

  String? setExistencia(String medId, double cantidad) {
    Medicamento? m;
    for (final x in meds) {
      if (x.id == medId) m = x;
    }
    if (m == null) return 'Medicamento no encontrado.';
    if (!tienePermiso(m.pacienteEmail, Permiso.editarMedicamentos)) {
      return 'No tienes permiso para modificar las existencias.';
    }
    final anterior = existencias[medId];
    final estadoAntes =
        anterior == null ? EstadoExistencia.normal : estadoExistencia(m);
    existencias[medId] = cantidad < 0 ? 0.0 : redondearUnidades(cantidad);
    _alertaExistencias(m, estadoAntes);
    _log(AccionBitacora.existenciaAjustada,
        paciente: m.pacienteEmail,
        tipoObjeto: 'medicamento',
        objetoId: medId,
        detalle:
            '${formatoUnidades(anterior ?? 0.0)} → ${formatoUnidades(existencias[medId]!)} unidades');
    _changed();
    return null;
  }

  // ---------- Vínculos de cuidado ----------
  /// Crea un vínculo. Con `cuidadorEmail` queda pendiente hasta que el
  /// cuidador lo acepte; sin él es solo un contacto y no otorga acceso.
  String? addCuidador(
    String nombre,
    String parentesco,
    String contacto, {
    String? cuidadorEmail,
    Set<Permiso> permisos = const {},
  }) {
    final u = current;
    if (u == null || u.rol != Rol.paciente) {
      return 'Solo un paciente puede invitar cuidadores.';
    }
    final correo = (cuidadorEmail ?? '').trim().toLowerCase();

    if (correo.isNotEmpty) {
      if (!tieneConsentimiento(
          u.email, TipoConsentimiento.compartirConCuidadores)) {
        return 'Primero otorga tu consentimiento para compartir información '
            'con cuidadores (Perfil y consentimientos).';
      }
      if (correo == u.email) return 'No puedes vincularte contigo mismo.';
      final destino = usuarioPorEmail(correo);
      if (destino == null || destino.rol != Rol.cuidador) {
        return 'No existe una cuenta de cuidador con ese correo.';
      }
      final duplicado = cuidadores.any((c) =>
          c.pacienteEmail == u.email &&
          c.cuidadorEmail == correo &&
          (c.estado == EstadoVinculo.activo ||
              c.estado == EstadoVinculo.pendiente));
      if (duplicado) return 'Ya existe un vínculo con esa persona.';
    }

    final c = Cuidador(
      id: _id(),
      nombre: nombre.trim(),
      parentesco: parentesco.trim(),
      contacto: contacto.trim(),
      pacienteEmail: u.email,
      cuidadorEmail: correo.isEmpty ? null : correo,
      estado: correo.isEmpty ? EstadoVinculo.activo : EstadoVinculo.pendiente,
      permisos: {...permisos},
    );
    cuidadores.add(c);
    _log(AccionBitacora.vinculoCreado,
        paciente: u.email,
        tipoObjeto: 'vinculo',
        objetoId: c.id,
        detalle: correo.isEmpty ? 'Solo contacto' : 'Invitación enviada');
    if (correo.isNotEmpty) {
      _notificar(
        destinatario: correo,
        tipo: TipoNotificacion.vinculo,
        titulo: 'Invitación para ser cuidador',
        cuerpo: '${u.nombre} te invitó a ser su cuidador.',
        refTipo: 'vinculo',
        refId: c.id,
        paciente: u.email,
      );
    }
    _changed();
    return null;
  }

  String? updateCuidador(
    Cuidador c,
    String nombre,
    String parentesco,
    String contacto, {
    Set<Permiso>? permisos,
  }) {
    if (current?.email != c.pacienteEmail) return 'Acción no autorizada.';
    c.nombre = nombre.trim();
    c.parentesco = parentesco.trim();
    c.contacto = contacto.trim();
    if (permisos != null && !setEquals(permisos, c.permisos)) {
      c.permisos = {...permisos};
      _log(AccionBitacora.permisosModificados,
          paciente: c.pacienteEmail, tipoObjeto: 'vinculo', objetoId: c.id);
    }
    _changed();
    return null;
  }

  /// Revoca el vínculo (conserva el registro con su fecha de revocación).
  void revocarCuidador(Cuidador c) {
    if (current?.email != c.pacienteEmail) return;
    if (c.estado == EstadoVinculo.revocado) return;
    c.estado = EstadoVinculo.revocado;
    c.fechaRevocacion = DateTime.now();
    _log(AccionBitacora.vinculoRevocado,
        paciente: c.pacienteEmail, tipoObjeto: 'vinculo', objetoId: c.id);
    _changed();
  }

  /// El cuidador acepta o rechaza una invitación dirigida a él.
  void responderInvitacion(Cuidador c, {required bool aceptar}) {
    if (current?.email != c.cuidadorEmail ||
        c.estado != EstadoVinculo.pendiente) {
      return;
    }
    c.estado = aceptar ? EstadoVinculo.activo : EstadoVinculo.rechazado;
    if (aceptar) c.fechaInicio = DateTime.now();
    _notificar(
      destinatario: c.pacienteEmail,
      tipo: TipoNotificacion.vinculo,
      titulo: aceptar ? 'Invitación aceptada' : 'Invitación rechazada',
      cuerpo:
          '${nombreDe(c.cuidadorEmail!)} ${aceptar ? 'aceptó' : 'rechazó'} ser tu cuidador.',
      refTipo: 'vinculo',
      refId: c.id,
      paciente: c.pacienteEmail,
    );
    _log(aceptar ? AccionBitacora.vinculoAceptado : AccionBitacora.vinculoRechazado,
        paciente: c.pacienteEmail, tipoObjeto: 'vinculo', objetoId: c.id);
    _changed();
  }

  // ---------- Datos personales ----------
  /// Copia legible de los datos de la persona usuaria (sin contraseña).
  String exportarDatos() {
    final u = current!;
    final ids = meds
        .where((m) => m.pacienteEmail == u.email)
        .map((m) => m.id)
        .toSet();
    final datos = {
      'exportadoEn': DateTime.now().toIso8601String(),
      'perfil': {
        'nombre': u.nombre,
        'email': u.email,
        'telefono': u.telefono,
        'fechaNacimiento': u.fechaNacimiento.toIso8601String(),
        'rol': u.rol.name,
        'estado': u.estado.name,
      },
      'medicamentos':
          meds.where((m) => m.pacienteEmail == u.email).map((m) => m.toJson()).toList(),
      'existencias': {
        for (final e in existencias.entries)
          if (ids.contains(e.key)) e.key: e.value,
      },
      'recordatorios': recordatorios
          .where((r) => r.pacienteEmail == u.email)
          .map((r) => r.toJson())
          .toList(),
      'tomas':
          tomas.where((t) => t.pacienteEmail == u.email).map((t) => t.toJson()).toList(),
      'vinculos': cuidadores
          .where((c) => c.pacienteEmail == u.email || c.cuidadorEmail == u.email)
          .map((c) => c.toJson())
          .toList(),
      'consentimientos': consentimientos
          .where((c) => c.usuarioEmail == u.email)
          .map((c) => c.toJson())
          .toList(),
      'configuracion': configDe(u.email).toJson(),
      'notificaciones': misNotificaciones.map((n) => n.toJson()).toList(),
      'bitacora': miBitacora.map((e) => e.toJson()).toList(),
    };
    _log(AccionBitacora.datosExportados,
        paciente: u.rol == Rol.paciente ? u.email : null);
    _changed();
    return const JsonEncoder.withIndent('  ').convert(datos);
  }

  /// Elimina la cuenta y sus datos (en el servidor y en el teléfono) tras
  /// confirmar la contraseña.
  Future<String?> eliminarCuenta(String pass) async {
    final u = current;
    if (u == null) return 'No hay una sesión activa.';
    if (!await _reautenticar(pass)) return 'La contraseña no es correcta';

    final email = u.email;

    // Primero el servidor: si falla, no se borra nada local.
    try {
      sync?.detener();
      await sync?.borrarDatosNube(email);
      await FirebaseAuth.instance.currentUser?.delete();
    } catch (_) {
      await iniciarNube();
      return 'No se pudo eliminar la cuenta en el servidor. '
          'Revisa tu internet e inténtalo de nuevo.';
    }

    final medIds =
        meds.where((m) => m.pacienteEmail == email).map((m) => m.id).toSet();

    meds.removeWhere((m) => m.pacienteEmail == email);
    tomas.removeWhere((t) => t.pacienteEmail == email);
    recordatorios.removeWhere((r) => r.pacienteEmail == email);
    notificaciones.removeWhere(
        (n) => n.destinatarioEmail == email || n.pacienteEmail == email);
    for (final id in medIds) {
      existencias.remove(id);
      snoozeUntil.remove(id);
    }
    cuidadores.removeWhere((c) => c.pacienteEmail == email);
    for (final c in cuidadores) {
      if (c.cuidadorEmail == email &&
          (c.estado == EstadoVinculo.activo ||
              c.estado == EstadoVinculo.pendiente)) {
        c.estado = EstadoVinculo.revocado;
        c.fechaRevocacion = DateTime.now();
      }
    }
    consentimientos.removeWhere((c) => c.usuarioEmail == email);
    _configs.remove(email);
    users.removeWhere((x) => x.email == email);

    // Se retiran las referencias personales de la bitácora y se vuelve a
    // sellar la cadena. El registro de la eliminación no guarda el correo.
    _bitacora = _bitacora
        .where((e) => e.paciente != email && e.actor != email)
        .toList();
    _log(AccionBitacora.cuentaEliminada, usarActor: false);
    _resellarBitacora();

    current = null;
    bloqueada = false;
    _changed();
    return null;
  }
}