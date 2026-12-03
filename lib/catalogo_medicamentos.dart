/// Quita acentos, pasa a minúsculas y colapsa espacios.
String normalizarTexto(String s) {
  const de = 'áàäâãéèëêíìïîóòöôõúùüûñ';
  const a = 'aaaaaeeeeiiiiooooouuuun';
  var r = s.trim().toLowerCase();
  for (var i = 0; i < de.length; i++) {
    r = r.replaceAll(de[i], a[i]);
  }
  return r.replaceAll(RegExp(r'\s+'), ' ');
}

class CatalogoMed {
  final String nombre;
  final List<String> alias;
  final List<String> presentaciones;

  const CatalogoMed(this.nombre,
      {this.alias = const [], this.presentaciones = const []});
}

// Amplía esta lista con tus medicamentos. Las presentaciones deben coincidir
// con productos reales; la app solo organiza datos, no recomienda dosis.
const List<CatalogoMed> kCatalogoMedicamentos = [
  CatalogoMed('Paracetamol', alias: ['Acetaminofén'], presentaciones: [
    'Tableta de 500 mg',
    'Tableta de 650 mg',
    'Suspensión de 160 mg/5 ml',
  ]),
  CatalogoMed('Ibuprofeno', presentaciones: [
    'Tableta de 200 mg',
    'Tableta de 400 mg',
    'Suspensión de 100 mg/5 ml',
  ]),
  CatalogoMed('Loratadina',
      presentaciones: ['Tableta de 10 mg', 'Jarabe de 1 mg/ml']),
  CatalogoMed('Cetirizina',
      presentaciones: ['Tableta de 10 mg', 'Solución de 1 mg/ml']),
  CatalogoMed('Omeprazol',
      presentaciones: ['Cápsula de 20 mg', 'Cápsula de 40 mg']),
  CatalogoMed('Amoxicilina', presentaciones: [
    'Cápsula de 500 mg',
    'Suspensión de 250 mg/5 ml',
    'Suspensión de 400 mg/5 ml',
  ]),
  CatalogoMed('Metformina', presentaciones: [
    'Tableta de 500 mg',
    'Tableta de 850 mg',
    'Tableta de 1000 mg',
  ]),
  CatalogoMed('Losartán',
      presentaciones: ['Tableta de 50 mg', 'Tableta de 100 mg']),
  CatalogoMed('Naproxeno',
      presentaciones: ['Tableta de 250 mg', 'Tableta de 500 mg']),
  CatalogoMed('Azitromicina',
      presentaciones: ['Tableta de 500 mg', 'Suspensión de 200 mg/5 ml']),
];

/// Coincidencia exacta por nombre o alias (ignora acentos y mayúsculas).
CatalogoMed? buscarExacto(String texto) {
  final t = normalizarTexto(texto);
  if (t.isEmpty) return null;
  for (final m in kCatalogoMedicamentos) {
    if (normalizarTexto(m.nombre) == t ||
        m.alias.any((a) => normalizarTexto(a) == t)) {
      return m;
    }
  }
  return null;
}

/// Búsqueda para el selector: primero los que empiezan con el texto.
List<CatalogoMed> buscarCatalogo(String consulta) {
  final q = normalizarTexto(consulta);
  final lista = kCatalogoMedicamentos.where((m) {
    if (q.isEmpty) return true;
    return normalizarTexto(m.nombre).contains(q) ||
        m.alias.any((a) => normalizarTexto(a).contains(q));
  }).toList();
  lista.sort((a, b) {
    final aIni = normalizarTexto(a.nombre).startsWith(q) ? 0 : 1;
    final bIni = normalizarTexto(b.nombre).startsWith(q) ? 0 : 1;
    if (aIni != bIni) return aIni.compareTo(bIni);
    return a.nombre.compareTo(b.nombre);
  });
  return lista;
}

/// Nombre normalizado y unificado (acetaminofén -> paracetamol) para comparar.
String claveMedicamento(String nombre) =>
    normalizarTexto(buscarExacto(nombre)?.nombre ?? nombre);