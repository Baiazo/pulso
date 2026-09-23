import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../domain/analysis/context_clustering.dart';
import '../../domain/analysis/context_tracker.dart';
import '../db/database.dart' as db;

/// Modelo de agrupamento persistido de um veículo, com a estratégia que o
/// produziu.
class StoredContextModel {
  const StoredContextModel({
    required this.vehicleId,
    required this.estrategia,
    required this.model,
    required this.criadoEm,
  });

  final int vehicleId;
  final ContextStrategy estrategia;
  final ContextModel model;
  final DateTime criadoEm;
}

abstract class ContextModelRepository {
  /// Versão mais recente treinada para o veículo com a estratégia dada, ou
  /// `null` se ainda não houve treino (partida a frio: a regra opera).
  Future<StoredContextModel?> latest({
    required int vehicleId,
    required ContextStrategy estrategia,
  });

  Future<StoredContextModel> save({
    required int vehicleId,
    required ContextStrategy estrategia,
    required ContextModel model,
    required DateTime criadoEm,
  });
}

class LocalContextModelRepository implements ContextModelRepository {
  LocalContextModelRepository(this._db, {Uuid? uuid}) : _uuid = uuid ?? const Uuid();

  final db.AppDatabase _db;
  final Uuid _uuid;

  StoredContextModel _toDomain(db.ContextModel row) => StoredContextModel(
        vehicleId: row.vehicleId,
        estrategia: ContextStrategyInfo.fromJsonValue(row.estrategia),
        model: ContextModel.fromJson(
          jsonDecode(row.modeloJson) as Map<String, dynamic>,
        ),
        criadoEm: row.criadoEm,
      );

  @override
  Future<StoredContextModel?> latest({
    required int vehicleId,
    required ContextStrategy estrategia,
  }) async {
    final row = await (_db.select(_db.contextModels)
          ..where((t) =>
              t.vehicleId.equals(vehicleId) &
              t.estrategia.equals(estrategia.jsonValue))
          ..orderBy([(t) => OrderingTerm.desc(t.versao)])
          ..limit(1))
        .getSingleOrNull();
    return row == null ? null : _toDomain(row);
  }

  @override
  Future<StoredContextModel> save({
    required int vehicleId,
    required ContextStrategy estrategia,
    required ContextModel model,
    required DateTime criadoEm,
  }) async {
    final id = await _db.into(_db.contextModels).insert(
          db.ContextModelsCompanion.insert(
            uuid: _uuid.v4(),
            vehicleId: vehicleId,
            versao: model.versao,
            estrategia: estrategia.jsonValue,
            modeloJson: jsonEncode(model.toJson()),
            criadoEm: criadoEm,
          ),
        );
    final row = await (_db.select(_db.contextModels)..where((t) => t.id.equals(id)))
        .getSingle();
    return _toDomain(row);
  }
}
