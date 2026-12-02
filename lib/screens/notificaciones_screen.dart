import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../models.dart';
import '../theme.dart';
import 'botiquin_screen.dart';
import 'cuidadores_screen.dart';
import 'dashboard_cuidador.dart';
import 'notificacion_screen.dart';

/// Centro de notificaciones: canal, fecha de envío, estado y el elemento
/// relacionado. Tocar un aviso lo marca como leído y abre el elemento.
class NotificacionesScreen extends StatefulWidget {
  const NotificacionesScreen({super.key});

  @override
  State<NotificacionesScreen> createState() => _NotificacionesScreenState();
}

class _NotificacionesScreenState extends State<NotificacionesScreen> {
  bool _soloNoLeidas = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance
        .addPostFrameCallback((_) => context.read<AppState>().refrescarNotificaciones());
  }

  IconData _icono(TipoNotificacion t) => switch (t) {
        TipoNotificacion.recordatorioToma => Icons.alarm_rounded,
        TipoNotificacion.tomaOmitida => Icons.event_busy_rounded,
        TipoNotificacion.existenciasBajas => Icons.inventory_2_outlined,
        TipoNotificacion.vinculo => Icons.people_alt_outlined,
      };

  Color _color(TipoNotificacion t) => switch (t) {
        TipoNotificacion.recordatorioToma => kPrimario,
        TipoNotificacion.tomaOmitida => kRojo,
        TipoNotificacion.existenciasBajas => kNaranja,
        TipoNotificacion.vinculo => kAzul,
      };

  String _fecha(DateTime f) {
    final h = '${f.hour.toString().padLeft(2, '0')}:${f.minute.toString().padLeft(2, '0')}';
    final hoy = DateTime.now();
    if (mismoDia(f, hoy)) return 'Hoy $h';
    if (mismoDia(f, hoy.subtract(const Duration(days: 1)))) return 'Ayer $h';
    return '${f.day.toString().padLeft(2, '0')}/${f.month.toString().padLeft(2, '0')}/${f.year} $h';
  }

  void _abrir(BuildContext context, Notificacion n) {
    final app = context.read<AppState>();
    app.marcarLeida(n);

    switch (n.tipo) {
      case TipoNotificacion.recordatorioToma:
      case TipoNotificacion.tomaOmitida:
        Medicamento? med;
        for (final m in app.visibleMeds) {
          if (m.id == n.referenciaId) med = m;
        }
        if (med == null) {
          _aviso(context, 'Este medicamento ya no está disponible.');
          return;
        }
        if (app.current?.rol == Rol.paciente) {
          Navigator.push(context,
              MaterialPageRoute(builder: (_) => NotificacionScreen(med: med!)));
        } else {
          Navigator.push(context,
              MaterialPageRoute(builder: (_) => PacienteMedsScreen(email: med!.pacienteEmail)));
        }
      case TipoNotificacion.existenciasBajas:
        Navigator.push(
            context, MaterialPageRoute(builder: (_) => const BotiquinScreen()));
      case TipoNotificacion.vinculo:
        if (app.current?.rol == Rol.paciente) {
          Navigator.push(context,
              MaterialPageRoute(builder: (_) => const CuidadoresScreen()));
        } else {
          Navigator.pop(context); // las invitaciones están en el inicio
          _aviso(context, 'Responde la invitación desde el inicio.');
        }
    }
  }

  void _aviso(BuildContext context, String texto) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(texto), behavior: SnackBarBehavior.floating),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final todas = app.misNotificaciones;
    final lista = _soloNoLeidas ? todas.where((n) => !n.leida).toList() : todas;

    return Scaffold(
      backgroundColor: kFondo,
      appBar: AppBar(
        title: const Text('Notificaciones'),
        backgroundColor: kPrimario,
        foregroundColor: kBlanco,
        elevation: 0,
        actions: [
          if (app.noLeidas > 0)
            TextButton(
              onPressed: app.marcarTodasLeidas,
              child: const Text('Marcar leídas',
                  style: TextStyle(color: kBlanco)),
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: SegmentedButton<bool>(
                segments: [
                  const ButtonSegment(value: false, label: Text('Todas')),
                  ButtonSegment(
                      value: true, label: Text('Sin leer (${app.noLeidas})')),
                ],
                selected: {_soloNoLeidas},
                onSelectionChanged: (s) =>
                    setState(() => _soloNoLeidas = s.first),
              ),
            ),
            Expanded(
              child: lista.isEmpty
                  ? const Center(
                      child: Padding(
                        padding: EdgeInsets.all(24),
                        child: Text(
                          'No hay notificaciones.',
                          style: TextStyle(color: kTextoSecundario),
                        ),
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.all(16),
                      itemCount: lista.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (context, i) {
                        final n = lista[i];
                        return InkWell(
                          borderRadius: BorderRadius.circular(16),
                          onTap: () => _abrir(context, n),
                          child: Container(
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: n.leida ? kBlanco : kPrimarioClaro,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(color: kPrimarioClaro),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                CircleAvatar(
                                  backgroundColor: kBlanco,
                                  child: Icon(_icono(n.tipo), color: _color(n.tipo)),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        n.titulo,
                                        style: TextStyle(
                                          color: kOscuro,
                                          fontWeight: n.leida
                                              ? FontWeight.w600
                                              : FontWeight.w800,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(n.cuerpo),
                                      const SizedBox(height: 6),
                                      Text(
                                        '${_fecha(n.fechaEnvio)} · ${n.canal.label} · ${n.estado.label}',
                                        style: const TextStyle(
                                            color: kTextoSecundario, fontSize: 12),
                                      ),
                                    ],
                                  ),
                                ),
                                const Icon(Icons.chevron_right_rounded,
                                    color: kTextoSecundario),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
