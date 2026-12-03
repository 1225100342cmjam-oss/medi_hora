import 'package:flutter/material.dart';

import '../catalogo_medicamentos.dart';
import '../theme.dart';

/// Abre el buscador. Devuelve el nombre elegido, o null si se cancela.
Future<String?> mostrarSelectorMedicamento(BuildContext context) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    backgroundColor: kBlanco,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    builder: (_) => const _SelectorMedicamento(),
  );
}

class _SelectorMedicamento extends StatefulWidget {
  const _SelectorMedicamento();

  @override
  State<_SelectorMedicamento> createState() => _SelectorMedicamentoState();
}

class _SelectorMedicamentoState extends State<_SelectorMedicamento> {
  final _q = TextEditingController();
  String _consulta = '';

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  String _capitalizar(String s) =>
      s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

  @override
  Widget build(BuildContext context) {
    final resultados = buscarCatalogo(_consulta);
    final libre = _consulta.trim();
    final hayExacto = buscarExacto(libre) != null;

    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.75,
        child: Column(
          children: [
            const SizedBox(height: 10),
            Container(
              width: 42,
              height: 4,
              decoration: BoxDecoration(
                color: kPrimarioClaro,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: TextField(
                controller: _q,
                autofocus: true,
                onChanged: (v) => setState(() => _consulta = v),
                decoration: InputDecoration(
                  hintText: 'Busca el medicamento',
                  prefixIcon: const Icon(Icons.search_rounded, color: kPrimario),
                  filled: true,
                  fillColor: kFondo,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: const BorderSide(color: kPrimarioClaro),
                  ),
                ),
              ),
            ),
            Expanded(
              child: ListView(
                children: [
                  for (final m in resultados)
                    ListTile(
                      leading: const Icon(Icons.medication_outlined,
                          color: kPrimario),
                      title: Text(m.nombre),
                      subtitle: m.alias.isEmpty
                          ? null
                          : Text('También: ${m.alias.join(', ')}'),
                      onTap: () => Navigator.pop(context, m.nombre),
                    ),
                  if (libre.isNotEmpty && !hayExacto)
                    ListTile(
                      leading: const Icon(Icons.add_circle_outline,
                          color: kPrimario),
                      title: Text('Usar "$libre"'),
                      subtitle: const Text('No está en la lista'),
                      onTap: () =>
                          Navigator.pop(context, _capitalizar(libre)),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}