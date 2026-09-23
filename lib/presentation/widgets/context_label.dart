import '../../domain/analysis/context_clustering.dart';

/// Rótulo de um grupo do agrupamento de contexto. O grupo não tem nome
/// semântico — "urbano" ou "rodovia" seriam chute sobre o que o k-means
/// encontrou —, então vira "GRUPO n", numerado a partir de 1, o mesmo
/// formato do selo da tela de alertas.
String contextGroupLabel(int indiceGrupo) => 'GRUPO ${indiceGrupo + 1}';

/// Onde fica o grupo, em unidade de engenharia — "~48 km/h · 1900 rpm ·
/// ~4 min de motor" —, para o motorista reconhecer o regime por trás do
/// número.
///
/// Velocidade e rotação são as que ele lê no painel. A fase de
/// aquecimento (tempo desde a partida, em minutos) entra sempre: nos
/// modelos treinados com dados reais, é comum dois grupos terem a mesma
/// velocidade e rotação e diferirem só nela — um logo depois da partida,
/// outro com o motor já aquecido —, e sem ela as duas legendas sairiam
/// idênticas. Com a variante que agrupa também pela temperatura de
/// arrefecimento, a temperatura entra pelo mesmo motivo.
///
/// A carga não diz nada de relance, então só aparece quando é ela que
/// separa o grupo de outro do mesmo modelo: se a legenda sem carga
/// coincide com a de outro grupo, as duas ganham a carga. Assim, grupos
/// cujos centróides diferem em alguma variável têm legendas diferentes
/// sempre que a diferença sobrevive ao arredondamento exibido.
String describeContextGroup(ContextModel model, int indiceGrupo) {
  final semCarga = _describe(model, indiceGrupo, withLoad: false);
  for (var i = 0; i < model.k; i++) {
    if (i != indiceGrupo && _describe(model, i, withLoad: false) == semCarga) {
      return _describe(model, indiceGrupo, withLoad: true);
    }
  }
  return semCarga;
}

String _describe(ContextModel model, int indiceGrupo, {required bool withLoad}) {
  final centroid = model.centroidFisico(indiceGrupo);
  final parts = <String>[];
  for (var d = 0; d < model.features.length; d++) {
    final value = centroid[d];
    switch (model.features[d].pidKey) {
      case 'vehicle_speed':
        parts.add('~${value.round()} km/h');
      case 'engine_rpm':
        parts.add('${value.round()} rpm');
      case 'engine_load':
        if (withLoad) parts.add('${value.round()} % de carga');
      case 'run_time_since_start':
        parts.add(_warmUp(value));
      case 'coolant_temp':
        parts.add('${value.round()} °C');
    }
  }
  return parts.join(' · ');
}

/// Tempo desde a partida arredondado para minutos: o agrupamento mede a
/// fase de aquecimento numa escala de 300 s, e segundos na legenda seriam
/// precisão que o centróide não tem.
String _warmUp(double segundos) {
  final minutos = (segundos / 60).round();
  return minutos < 1 ? '<1 min de motor' : '~$minutos min de motor';
}
