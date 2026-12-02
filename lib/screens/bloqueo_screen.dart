import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../theme.dart';

/// Pantalla de bloqueo: pide el PIN (o la biometría) antes de mostrar datos
/// de salud. Se muestra encima de toda la app mientras `bloqueada` sea true.
class BloqueoScreen extends StatefulWidget {
  const BloqueoScreen({super.key});

  @override
  State<BloqueoScreen> createState() => _BloqueoScreenState();
}

class _BloqueoScreenState extends State<BloqueoScreen> {
  String _pin = '';
  String? _error;
  bool _verificando = false;
  bool _biometria = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _iniciarBiometria());
  }

  Future<void> _iniciarBiometria() async {
    final app = context.read<AppState>();
    if (!app.tienePin || !app.config.biometria) return;
    if (!await app.biometriaDisponible()) return;
    if (!mounted) return;
    setState(() => _biometria = true);
    await app.intentarBiometria('Desbloquea MediHora');
  }

  void _tecla(String d) {
    if (_verificando || _pin.length >= 6) return;
    setState(() {
      _pin += d;
      _error = null;
    });
  }

  void _borrar() {
    if (_verificando || _pin.isEmpty) return;
    setState(() => _pin = _pin.substring(0, _pin.length - 1));
  }

  Future<void> _confirmar() async {
    if (_verificando) return;
    if (_pin.length < 4) {
      setState(() => _error = 'Escribe de 4 a 6 dígitos.');
      return;
    }
    setState(() => _verificando = true);
    final err = await context.read<AppState>().desbloquearConPin(_pin);
    if (!mounted) return;
    setState(() {
      _verificando = false;
      if (err != null) {
        _error = err;
        _pin = '';
      }
    });
  }

  Widget _boton(String texto, VoidCallback? onTap, {IconData? icono}) {
    return Padding(
      padding: const EdgeInsets.all(6),
      child: SizedBox(
        width: 76,
        height: 64,
        child: OutlinedButton(
          onPressed: onTap,
          style: OutlinedButton.styleFrom(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
            side: const BorderSide(color: Color(0xFFB5CAE2)),
          ),
          child: icono != null
              ? Icon(icono, size: 26)
              : Text(texto,
                  style: const TextStyle(
                      fontSize: 26, fontWeight: FontWeight.w600)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();

    return Scaffold(
      backgroundColor: kFondo,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.lock_outline_rounded, size: 52, color: kPrimario),
                const SizedBox(height: 12),
                const Text(
                  'MediHora está bloqueada',
                  style: TextStyle(
                      color: kOscuro, fontSize: 22, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 6),
                Text(
                  'Hola, ${app.current?.nombre ?? ''}. Escribe tu PIN.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: kTextoSecundario),
                ),
                const SizedBox(height: 22),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < 6; i++)
                      Container(
                        width: 16,
                        height: 16,
                        margin: const EdgeInsets.symmetric(horizontal: 6),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: i < _pin.length ? kPrimario : Colors.transparent,
                          border: Border.all(color: kPrimario, width: 2),
                        ),
                      ),
                  ],
                ),
                SizedBox(
                  height: 34,
                  child: Center(
                    child: Text(
                      _error ?? '',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          color: kRojo, fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
                for (final fila in const [
                  ['1', '2', '3'],
                  ['4', '5', '6'],
                  ['7', '8', '9'],
                ])
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [for (final d in fila) _boton(d, () => _tecla(d))],
                  ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _biometria
                        ? _boton('', () => app.intentarBiometria('Desbloquea MediHora'),
                            icono: Icons.fingerprint_rounded)
                        : _boton('', null, icono: Icons.lock_outline_rounded),
                    _boton('0', () => _tecla('0')),
                    _boton('', _borrar, icono: Icons.backspace_outlined),
                  ],
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: 240,
                  height: 50,
                  child: FilledButton(
                    onPressed: _verificando ? null : _confirmar,
                    child: Text(_verificando ? 'Verificando...' : 'Desbloquear'),
                  ),
                ),
                const SizedBox(height: 6),
                TextButton(
                  onPressed: () => context.read<AppState>().logout(),
                  child: const Text('¿Olvidaste tu PIN? Cerrar sesión'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
