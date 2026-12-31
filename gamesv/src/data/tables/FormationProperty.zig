// 4.0 db_formationproperty.db / FormationProperty (20 rows): the initial
// values of the client's Time-advanced formation attributes (stamina, ascent
// energy, ...).  Only the fields the server pushes are modelled; the loader
// runs with ignore_unknown_fields, so the trigger/tag columns are skipped.
Id: i32,
InitValue: i32 = 0,
InitRecoveryRate: i32 = 0,
InitMax: i32 = 0,
Priority: i32 = 0,
