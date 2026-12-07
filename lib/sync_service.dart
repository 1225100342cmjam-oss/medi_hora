import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'package:firebase_messaging/firebase_messaging.dart';

import 'app_state.dart';

/// Entrada de bitácora pendiente de subir al servidor.
typedef BitacoraPendiente = ({
  String ruta,
  Map<String, dynamic> json,
  String id,
  String cadena,
});

/// Sincroniza los datos de [AppState] con Firestore y registra el token de
/// notificaciones push (FCM).
///
/// Subida: compara cada documento con lo último subido o recibido y solo
/// escribe lo que cambió. Bajada: aplica únicamente los cambios (`docChanges`),
/// nunca reemplaza listas completas. Conflictos: gana la última escritura por
/// documento.
class SyncService {
  SyncService(this._app);

  final AppState _app;
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  /// ruta -> último JSON subido o recibido.
  final Map<String, String> _ultimo = {};

  /// Rutas que el servidor rechazó (permisos); no se reintentan en la sesión.
  final Set<String> _rechazados = {};

  final Map<String, List<StreamSubscription>> _porPaciente = {};
  final List<StreamSubscription> _cuenta = [];
  final List<StreamSubscription> _push = [];
  Future<void> _cola = Future.value();

  static const _cols = [
    'meds',
    'recordatorios',
    'tomas',
    'existencias',
    'config',
    'consentimientos',
  ];

  /// Solo estas rutas se borran del servidor cuando desaparecen localmente.
  static const _borrables = ['patients/', 'vinculos/'];

  // ---------------------------------------------------------------- Subida
   void empujar(
    Map<String, Map<String, dynamic>> docs, [
    List<BitacoraPendiente> bitacora = const [],
  ]) {
    // Con el correo sin verificar las reglas rechazan todo.
    if (FirebaseAuth.instance.currentUser?.emailVerified != true) return;
    _cola = _cola
        .then((_) => _empujar(docs, bitacora))
        .catchError((Object err) => debugPrint('Sync: $err'));
  }

  Future<void> _empujar(
    Map<String, Map<String, dynamic>> docs,
    List<BitacoraPendiente> bitacora,
  ) async {
    // Los vínculos van primero para que las reglas permitan los avisos.
    for (final soloVinculos in [true, false]) {
      for (final e in docs.entries) {
        if (e.key.startsWith('vinculos/') != soloVinculos) continue;
        try {
          final js = jsonEncode(e.value);
          if (_ultimo[e.key] == js || _rechazados.contains(e.key)) continue;
          await _db.doc(e.key).set(e.value);
          _ultimo[e.key] = js;
        } on FirebaseException catch (err) {
          debugPrint('Sync: no se pudo escribir ${e.key}: ${err.code}');
          if (err.code == 'permission-denied') _rechazados.add(e.key);
        } catch (err) {
          debugPrint('Sync: error en ${e.key}: $err');
        }
      }
    }
    // Bajas: solo datos del paciente y vínculos.
    for (final ruta in _ultimo.keys.toList()) {
      if (docs.containsKey(ruta) || !_borrables.any(ruta.startsWith)) continue;
      try {
        await _db.doc(ruta).delete();
      } catch (_) {}
      _ultimo.remove(ruta);
    }

    // Bitácora: solo se crean entradas, nunca se modifican. Se suben en
    // orden y, si una cadena falla, se detiene para no dejar huecos.
    final bloqueadas = <String>{};
    var subio = false;
    for (final b in bitacora) {
      if (bloqueadas.contains(b.cadena)) continue;
      if (_rechazados.contains(b.ruta)) {
        bloqueadas.add(b.cadena);
        continue;
      }
      try {
        await _db.doc(b.ruta).set(b.json);
        _app.bitacoraSubida(b.id);
        subio = true;
      } on FirebaseException catch (err) {
        bloqueadas.add(b.cadena);
        if (err.code == 'permission-denied') _rechazados.add(b.ruta);
      } catch (_) {
        bloqueadas.add(b.cadena);
      }
    }
    if (subio) _app.persistir();
  }

  /// Marca un documento como ya sincronizado (llegó del servidor).
  void marcar(String ruta, Map<String, dynamic> json) =>
      _ultimo[ruta] = jsonEncode(json);

  /// Olvida un documento que el servidor eliminó.
  void olvidar(String ruta) => _ultimo.remove(ruta);

  // --------------------------------------------------------------- Bajada
  void _alCambiar(
      String col, String clave, QuerySnapshot<Map<String, dynamic>> q) {
    final nuevos = <Map<String, dynamic>>[];
    final borrados = <Map<String, dynamic>>[];
    for (final c in q.docChanges) {
      final data = c.doc.data() ?? {'id': c.doc.id};
      (c.type == DocumentChangeType.removed ? borrados : nuevos).add(data);
    }
    if (nuevos.isEmpty && borrados.isEmpty) return;
    _app.aplicarRemoto(col, clave, nuevos, borrados: borrados);
  }

  /// Escucha los vínculos y avisos del usuario.
  void iniciar(String yo, {bool bitacora = false}) {
    detener();
    _cuenta.add(_db
        .collection('vinculos')
        .where('pacienteEmail', isEqualTo: yo)
        .snapshots()
        .listen((q) => _alCambiar('vinculos_paciente', yo, q),
            onError: (_) {}));
    _cuenta.add(_db
        .collection('vinculos')
        .where('cuidadorEmail', isEqualTo: yo)
        .snapshots()
        .listen((q) => _alCambiar('vinculos_cuidador', yo, q),
            onError: (_) {}));
    _cuenta.add(_db
        .collection('notificaciones')
        .where('destinatarioEmail', isEqualTo: yo)
        .snapshots()
        .listen((q) => _alCambiar('notificaciones', yo, q), onError: (_) {}));
    // El paciente ve la bitácora de su cuenta (incluye lo que hacen sus
    // cuidadores). Los cuidadores no la leen.
    if (bitacora) {
      _cuenta.add(_db
          .collection('patients/$yo/bitacora')
          .snapshots()
          .listen((q) => _alCambiar('bitacora', yo, q), onError: (_) {}));
    }
  }

  /// Escucha los datos de estos pacientes y deja de escuchar a los demás.
  void reconciliar(Set<String> pacientes) {
    for (final p in _porPaciente.keys.toList()) {
      if (pacientes.contains(p)) continue;
      for (final s in _porPaciente.remove(p)!) {
        s.cancel();
      }
    }
    for (final p in pacientes) {
      if (_porPaciente.containsKey(p)) continue;
      _porPaciente[p] = [
        for (final col in _cols)
          _db.collection('patients/$p/$col').snapshots().listen(
                (q) => _alCambiar(col, p, q),
                onError: (_) {},
              ),
      ];
    }
  }

  void detener() {
    for (final s in [..._cuenta, ..._push]) {
      s.cancel();
    }
    _cuenta.clear();
    _push.clear();
    for (final l in _porPaciente.values) {
      for (final s in l) {
        s.cancel();
      }
    }
    _porPaciente.clear();
    _ultimo.clear();
    _rechazados.clear();
  }

  // ------------------------------------------------------------ Push (FCM)
  Future<void> registrarToken(
    String email, {
    void Function(String titulo, String cuerpo)? alPrimerPlano,
  }) async {
    final fm = FirebaseMessaging.instance;
    await fm.requestPermission();
    final ref = _db.doc('users/$email');

    final t = await fm.getToken();
    if (t != null) {
      await ref.set(
          {'tokens': FieldValue.arrayUnion([t])}, SetOptions(merge: true));
    }
    _push.add(fm.onTokenRefresh.listen((n) => ref.set(
        {'tokens': FieldValue.arrayUnion([n])}, SetOptions(merge: true))));

    // Con la app abierta FCM no muestra nada solo: se usa la alarma local.
    _push.add(FirebaseMessaging.onMessage.listen((m) {
      final n = m.notification;
      if (n != null) alPrimerPlano?.call(n.title ?? 'MediHora', n.body ?? '');
    }));
  }

  Future<void> quitarToken(String email) async {
    try {
      final t = await FirebaseMessaging.instance.getToken();
      if (t != null) {
        await _db.doc('users/$email').set(
            {'tokens': FieldValue.arrayRemove([t])}, SetOptions(merge: true));
      }
      await FirebaseMessaging.instance.deleteToken();
    } catch (_) {}
  }

  /// Para que la función de push respete "ocultar medicamento en bloqueo".
  Future<void> publicarPreferencias(String email, {required bool ocultar}) =>
      _db
          .doc('users/$email')
          .set({'ocultarEnBloqueo': ocultar}, SetOptions(merge: true));

  // ------------------------------------------------------- Eliminar cuenta
  /// Borra del servidor todo lo del paciente, sus vínculos, sus avisos y su
  /// perfil. Lanza una excepción si algo falla.
  Future<void> borrarDatosNube(String email) async {
    Future<void> vaciar(Query<Map<String, dynamic>> q) async {
      while (true) {
        final s = await q.limit(400).get();
        if (s.docs.isEmpty) return;
        final lote = _db.batch();
        for (final d in s.docs) {
          lote.delete(d.reference);
        }
        await lote.commit();
      }
    }

    for (final col in [..._cols, 'bitacora']) {
      await vaciar(_db.collection('patients/$email/$col'));
    }
    await vaciar(_db.collection('users/$email/bitacora'));
    await vaciar(
        _db.collection('vinculos').where('pacienteEmail', isEqualTo: email));
    await vaciar(_db
        .collection('notificaciones')
        .where('destinatarioEmail', isEqualTo: email));
    await _db.doc('users/$email').delete();
  }
}