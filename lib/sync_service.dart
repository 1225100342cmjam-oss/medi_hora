import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_messaging/firebase_messaging.dart';

import 'app_state.dart';

class SyncService {
  SyncService(this._app);

  final AppState _app;
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  /// ruta -> último JSON subido o recibido (para subir solo lo que cambió).
  final Map<String, String> _ultimo = {};
  final Set<String> _rechazados = {};
  final Map<String, List<StreamSubscription>> _porPaciente = {};
  final List<StreamSubscription> _cuenta = [];
  Future<void> _cola = Future.value();
  String? _yo;

  static const _cols = ['meds', 'recordatorios', 'tomas', 'existencias', 'config'];
  static const _borrables = ['patients/', 'vinculos/'];

  // ---------- Subida ----------
  void empujar(Map<String, Map<String, dynamic>> docs) {
    _cola = _cola.then((_) => _empujar(docs)).catchError((_) {});
  }

  Future<void> _empujar(Map<String, Map<String, dynamic>> docs) async {
    // Los vínculos van primero para que las reglas permitan los avisos.
    for (final soloVinculos in [true, false]) {
      for (final e in docs.entries) {
        if (e.key.startsWith('vinculos/') != soloVinculos) continue;
        final js = jsonEncode(e.value);
        if (_ultimo[e.key] == js || _rechazados.contains(e.key)) continue;
        try {
          await _db.doc(e.key).set(e.value);
          _ultimo[e.key] = js;
        } on FirebaseException catch (err) {
          if (err.code == 'permission-denied') _rechazados.add(e.key);
        }
      }
    }
    // Bajas: solo en datos del paciente y vínculos.
    for (final ruta in _ultimo.keys.toList()) {
      if (docs.containsKey(ruta) || !_borrables.any(ruta.startsWith)) continue;
      try {
        await _db.doc(ruta).delete();
      } catch (_) {}
      _ultimo.remove(ruta);
    }
  }

  /// Tras aplicar datos remotos: marca todo como ya sincronizado.
  void alinear(Map<String, Map<String, dynamic>> docs) {
    _ultimo
      ..removeWhere((k, _) => !docs.containsKey(k))
      ..addAll({for (final e in docs.entries) e.key: jsonEncode(e.value)});
  }

  // ---------- Escucha ----------
  void iniciar(String yo) {
    detener();
    _yo = yo;
    _cuenta.add(_db
        .collection('vinculos')
        .where('pacienteEmail', isEqualTo: yo)
        .snapshots()
        .listen((q) => _app.aplicarRemoto('vinculos_paciente', yo,
            [for (final d in q.docs) d.data()]), onError: (_) {}));
    _cuenta.add(_db
        .collection('vinculos')
        .where('cuidadorEmail', isEqualTo: yo)
        .snapshots()
        .listen((q) => _app.aplicarRemoto('vinculos_cuidador', yo,
            [for (final d in q.docs) d.data()]), onError: (_) {}));
    _cuenta.add(_db
        .collection('notificaciones')
        .where('destinatarioEmail', isEqualTo: yo)
        .snapshots()
        .listen((q) => _app.aplicarRemoto('notificaciones', yo,
            [for (final d in q.docs) d.data()]), onError: (_) {}));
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
                (q) => _app.aplicarRemoto(col, p, [for (final d in q.docs) d.data()]),
                onError: (_) {},
              ),
      ];
    }
  }

  void detener() {
    for (final s in _cuenta) {
      s.cancel();
    }
    _cuenta.clear();
    for (final l in _porPaciente.values) {
      for (final s in l) {
        s.cancel();
      }
    }
    _porPaciente.clear();
    _ultimo.clear();
    _rechazados.clear();
  }

  // ---------- Push (FCM) ----------
  Future<void> registrarToken(String email, {void Function(String, String)? alPrimerPlano}) async {
    final fm = FirebaseMessaging.instance;
    await fm.requestPermission();
    final ref = _db.doc('users/$email');

    final t = await fm.getToken();
    if (t != null) {
      await ref.set({'tokens': FieldValue.arrayUnion([t])}, SetOptions(merge: true));
    }
    fm.onTokenRefresh.listen((n) =>
        ref.set({'tokens': FieldValue.arrayUnion([n])}, SetOptions(merge: true)));

    // Con la app abierta FCM no muestra nada solo: lo hacemos con tus alarmas locales.
    FirebaseMessaging.onMessage.listen((m) {
      final n = m.notification;
      if (n != null) alPrimerPlano?.call(n.title ?? 'MediHora', n.body ?? '');
    });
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

  /// Para que la función respete la opción de pantalla de bloqueo discreta.
  Future<void> publicarPreferencias(String email, {required bool ocultar}) =>
      _db.doc('users/$email').set({'ocultarEnBloqueo': ocultar}, SetOptions(merge: true));
}