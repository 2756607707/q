const DataTables = @This();
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const pb = @import("proto").pb;
const WeaponItem = @import("../fs/WeaponItem.zig");
pub const Config = @import("zon/config.zon");
const ConcertoExceptions: []const i32 = @import("zon/concerto_exceptions.zon");

pub const RoleInfo = @import("tables/RoleInfo.zig");
pub const RoleBeHitMap = @import("tables/RoleBeHitMap.zig");
pub const MainRoleConfig = @import("tables/MainRoleConfig.zig");
pub const BaseProperty = @import("tables/BaseProperty.zig");
pub const FunctionCondition = @import("tables/FunctionCondition.zig");
pub const RolePropertyGrowth = @import("tables/RolePropertyGrowth.zig");
pub const MonsterPropertyGrowth = @import("tables/MonsterPropertyGrowth.zig");
pub const MonsterInfo = @import("tables/MonsterInfo.zig");
pub const MonsterHandBook = @import("tables/MonsterHandBook.zig");
pub const PhotographHandBook = @import("tables/PhotographHandBook.zig");
pub const PhantomHandBook = @import("tables/PhantomHandBook.zig");
pub const GeographyHandBook = @import("tables/GeographyHandBook.zig");
pub const AnimalHandBook = @import("tables/AnimalHandBook.zig");
pub const ItemHandBook = @import("tables/ItemHandBook.zig");
pub const ChipHandBook = @import("tables/ChipHandBook.zig");
pub const NounHandBook = @import("tables/NounHandBook.zig");
pub const ExploreProgress = @import("tables/ExploreProgress.zig");
pub const InstanceDungeon = @import("tables/InstanceDungeon.zig");
pub const InstanceDungeonEntrance = @import("tables/InstanceDungeonEntrance.zig");
pub const Buff = @import("tables/Buff.zig");
pub const SummonCfg = @import("tables/SummonCfg.zig");
pub const ModelConfigPreload = @import("tables/ModelConfigPreload.zig");
pub const CharacterPartConfig = @import("tables/CharacterPartConfig.zig");
pub const GameplayTagParent = @import("tables/GameplayTagParent.zig");
pub const GameplayTagRemap = @import("tables/GameplayTagRemap.zig");
pub const BattleTag = @import("tables/BattleTag.zig");
pub const BlueprintConfig = @import("tables/BlueprintConfig.zig");
pub const RoleSkin = @import("tables/RoleSkin.zig");
pub const FlySkinConfig = @import("tables/FlySkinConfig.zig");
pub const WeaponSkin = @import("tables/WeaponSkin.zig");
pub const Ornament = @import("tables/Ornament.zig");
pub const TemplateConfig = @import("tables/TemplateConfig.zig");
pub const ExploreTools = @import("tables/ExploreTools.zig");
pub const WeaponConf = @import("tables/WeaponConf.zig");
pub const WeaponBaseAttributes = @import("tables/WeaponBaseAttributes.zig");
pub const WeaponPropertyGrowth = @import("tables/WeaponPropertyGrowth.zig");
pub const WeaponReson = @import("tables/WeaponReson.zig");
pub const WeaponExpItem = @import("tables/WeaponExpItem.zig");
pub const WeaponLevel = @import("tables/WeaponLevel.zig");
pub const WeaponBreach = @import("tables/WeaponBreach.zig");
pub const RoleBreach = @import("tables/RoleBreach.zig");
pub const RoleExpItem = @import("tables/RoleExpItem.zig");
pub const RoleLevelConsume = @import("tables/RoleLevelConsume.zig");
pub const SkillLevel = @import("tables/SkillLevel.zig");
pub const SkillDescription = @import("tables/SkillDescription.zig");
pub const LevelEntityConfig = @import("tables/LevelEntityConfig.zig");
pub const Damage = @import("tables/Damage.zig");
pub const Area = @import("tables/Area.zig");
pub const InfrV2TreeBuild = @import("tables/InfrV2TreeBuild.zig");
pub const InfrRoadBuild = @import("tables/InfrRoadBuild.zig");
pub const Teleporter = @import("tables/Teleporter.zig");
pub const Activity = @import("tables/Activity.zig");
pub const MapFog = @import("tables/MapFog.zig");
pub const MultiMap = @import("tables/MultiMap.zig");
pub const MapBlockInfo = @import("tables/MapBlockInfo.zig");
pub const ExploreProgressReward = @import("tables/ExploreProgressReward.zig");
pub const ExploreReward = @import("tables/ExploreReward.zig");
pub const ExploreScore = @import("tables/ExploreScore.zig");
pub const Flow = @import("tables/Flow.zig");
pub const Skill = @import("tables/Skill.zig");
pub const SkillTree = @import("tables/SkillTree.zig");
pub const ResonantChain = @import("tables/ResonantChain.zig");
pub const RogueResCharacterBuff = @import("tables/RogueResCharacterBuff.zig");
pub const HonamiStoryEffect = @import("tables/HonamiStoryEffect.zig");
pub const ComboTeaching = @import("tables/ComboTeaching.zig");
pub const EntitySkillPreload = @import("tables/EntitySkillPreload.zig");
pub const CommonSkillPreload = @import("tables/CommonSkillPreload.zig");
pub const FavorWord = @import("tables/FavorWord.zig");
pub const FavorStory = @import("tables/FavorStory.zig");
pub const FavorGoods = @import("tables/FavorGoods.zig");
pub const FavorLevel = @import("tables/FavorLevel.zig");
pub const Motion = @import("tables/Motion.zig");
pub const GuideGroup = @import("tables/GuideGroup.zig");
pub const AdventureTask = @import("tables/AdventureTask.zig");
pub const AdventureTaskChapter = @import("tables/AdventureTaskChapter.zig");
pub const RecordConfig = @import("tables/RecordConfig.zig");
pub const RecordCondition = @import("tables/RecordCondition.zig");
pub const MonsterDetection = @import("tables/MonsterDetection.zig");
pub const DungeonDetection = @import("tables/DungeonDetection.zig");
pub const SilentAreaDetection = @import("tables/SilentAreaDetection.zig");
pub const DetectionText = @import("tables/DetectionText.zig");
pub const InstanceEnterControl = @import("tables/InstanceEnterControl.zig");
pub const ExchangeShared = @import("tables/ExchangeShared.zig");
pub const MonthCardContent = @import("tables/MonthCardContent.zig");
pub const PhotoMemoryCollect = @import("tables/PhotoMemoryCollect.zig");
pub const PhotoMemoryTopic = @import("tables/PhotoMemoryTopic.zig");
pub const RoleDevProsList = @import("tables/RoleDevProsList.zig");
pub const RoleDevProsProject = @import("tables/RoleDevProsProject.zig");
pub const WeatherSwitch = @import("tables/WeatherSwitch.zig");
pub const Pay = @import("tables/Pay.zig");
pub const PayItem = @import("tables/PayItem.zig");
pub const PayShop = @import("tables/PayShop.zig");
pub const PayShopTab = @import("tables/PayShopTab.zig");
pub const PayShopRecommend = @import("tables/PayShopRecommend.zig");
pub const PayGift = @import("tables/PayGift.zig");
pub const ForgeFormula = @import("tables/ForgeFormula.zig");
pub const ForgeSkill = @import("tables/ForgeSkill.zig");
pub const ShopInfo = @import("tables/ShopInfo.zig");
pub const ShopFixed = @import("tables/ShopFixed.zig");
pub const LoadingLevelArea = @import("tables/LoadingLevelArea.zig");
pub const ItemExchangeContent = @import("tables/ItemExchangeContent.zig");
pub const ItemExchangeLimit = @import("tables/ItemExchangeLimit.zig");
pub const Liveness = @import("tables/Liveness.zig");
pub const LivenessTask = @import("tables/LivenessTask.zig");
pub const SlashAndTowerCfg = @import("tables/SlashAndTowerCfg.zig");
pub const SlashAndTowerReward = @import("tables/SlashAndTowerReward.zig");
pub const SlashAndTowerSeason = @import("tables/SlashAndTowerSeason.zig");
pub const SlashTowerStageInfo = @import("tables/SlashTowerStageInfo.zig");
pub const CharacterInitInfo = @import("tables/CharacterInitInfo.zig");
pub const SkillBranchBuff = @import("tables/SkillBranchBuff.zig");
pub const PhonographAlbum = @import("tables/PhonographAlbum.zig");
pub const PhonographMusic = @import("tables/PhonographMusic.zig");
pub const BackgroundCard = @import("tables/BackgroundCard.zig");
pub const PlayerHeadRe = @import("tables/PlayerHeadRe.zig");
pub const PlayerTitle = @import("tables/PlayerTitle.zig");
pub const MotorTechTree = @import("tables/MotorTechTree.zig");
pub const MotorScene = @import("tables/MotorScene.zig");
pub const MotorLvl = @import("tables/MotorLvl.zig");
pub const MotorTech = @import("tables/MotorTech.zig");
pub const MotorTechLv = @import("tables/MotorTechLv.zig");
pub const MotorTask = @import("tables/MotorTask.zig");
pub const MotorSkin = @import("tables/MotorSkin.zig");
pub const MotorSticker = @import("tables/MotorSticker.zig");
pub const MotorStickerPart = @import("tables/MotorStickerPart.zig");
pub const MotorLoadProject = @import("tables/MotorLoadProject.zig");
pub const MotorGeneralPreview = @import("tables/MotorGeneralPreview.zig");
pub const MotorDecalIp = @import("tables/MotorDecalIp.zig");
pub const MotorLinkageIp = @import("tables/MotorLinkageIp.zig");
pub const MotorFrame = @import("tables/MotorFrame.zig");
pub const MotorDecorations = @import("tables/MotorDecorations.zig");
pub const MotorDecorationsPart = @import("tables/MotorDecorationsPart.zig");
pub const Gacha = @import("tables/Gacha.zig");
pub const GachaPool = @import("tables/GachaPool.zig");
pub const GachaViewInfo = @import("tables/GachaViewInfo.zig");
pub const GachaTextureInfo = @import("tables/GachaTextureInfo.zig");
pub const AiStateMachineConfig = @import("tables/AiStateMachineConfig.zig");
pub const AiBase = @import("tables/AiBase.zig");
pub const PhantomItem = @import("tables/PhantomItem.zig");
pub const PhantomSkill = @import("tables/PhantomSkill.zig");
pub const PhantomSummonGroup = @import("tables/PhantomSummonGroup.zig");
pub const PhantomFetter = @import("tables/PhantomFetter.zig");
pub const PhantomFetterGroup = @import("tables/PhantomFetterGroup.zig");
pub const PhantomDirectRefining = @import("tables/PhantomDirectRefining.zig");
pub const RefineRecommend = @import("tables/RefineRecommend.zig");
pub const PhantomManagePlanConfig = @import("tables/PhantomManagePlanConfig.zig");
pub const PhantomManagePlanV2 = @import("tables/PhantomManagePlanV2.zig");
pub const PhantomMainProperty = @import("tables/PhantomMainProperty.zig");
pub const PhantomMainPropItem = @import("tables/PhantomMainPropItem.zig");
pub const PhantomSubProperty = @import("tables/PhantomSubProperty.zig");
pub const PhantomRarity = @import("tables/PhantomRarity.zig");
pub const PhantomRecommend = @import("tables/PhantomRecommend.zig");
pub const PhantomQuality = @import("tables/PhantomQuality.zig");
pub const PhantomGrowth = @import("tables/PhantomGrowth.zig");
pub const PhantomLevel = @import("tables/PhantomLevel.zig");
pub const PhantomExpItem = @import("tables/PhantomExpItem.zig");
pub const PhantomVicePolishConfig = @import("tables/PhantomVicePolishConfig.zig");
pub const CalabashLevel = @import("tables/CalabashLevel.zig");
pub const CalabashDevelopReward = @import("tables/CalabashDevelopReward.zig");
pub const CalabashDevelopCondition = @import("tables/CalabashDevelopCondition.zig");
pub const CalabashSkin = @import("tables/CalabashSkin.zig");
pub const DropPackage = @import("tables/DropPackage.zig");
pub const DragonPool = @import("tables/DragonPool.zig");
pub const DarkCoastDelivery = @import("tables/DarkCoastDelivery.zig");
pub const PropValue = @import("tables/PropValue.zig");
pub const MechaModel = @import("tables/MechaModel.zig");
pub const MechaPart = @import("tables/MechaPart.zig");
pub const MechaPartType = @import("tables/MechaPartType.zig");
pub const MechaPreset = @import("tables/MechaPreset.zig");
pub const MechaPresetPart = @import("tables/MechaPresetPart.zig");
pub const MechaDyeColor = @import("tables/MechaDyeColor.zig");
pub const MechaDyeZone = @import("tables/MechaDyeZone.zig");
pub const MechaLevel = @import("tables/MechaLevel.zig");
pub const MechaModelStuntInfo = @import("tables/MechaModelStuntInfo.zig");
pub const MechaDynamicStunt = @import("tables/MechaDynamicStunt.zig");
pub const MechaPropertyGrowth = @import("tables/MechaPropertyGrowth.zig");
pub const MechaScene = @import("tables/MechaScene.zig");
pub const Quest = @import("tables/Quest.zig");
pub const QuestData = @import("tables/QuestData.zig");
pub const QuestTreeNode = @import("tables/QuestTreeNode.zig");
pub const QuestTreeNodeUnlock = @import("tables/QuestTreeNodeUnlock.zig");
pub const QuestTreeChapter = @import("tables/QuestTreeChapter.zig");
pub const QuestBranchConfig = @import("tables/QuestBranchConfig.zig");
pub const QuestBranchPageConfig = @import("tables/QuestBranchPageConfig.zig");
pub const QuestBranchComponentGroup = @import("tables/QuestBranchComponentGroup.zig");
pub const QuestTimePointConfig = @import("tables/QuestTimePointConfig.zig");
pub const QuestReviewEntry = @import("tables/QuestReviewEntry.zig");
pub const QuestReviewTab = @import("tables/QuestReviewTab.zig");
pub const QuestReviewTree = @import("tables/QuestReviewTree.zig");
pub const QuestReviewLine = @import("tables/QuestReviewLine.zig");
pub const QuestReviewNode = @import("tables/QuestReviewNode.zig");
pub const PlotType = @import("tables/PlotType.zig");
pub const Condition = @import("tables/Condition.zig");
pub const ConditionGroup = @import("tables/ConditionGroup.zig");
pub const Building = @import("tables/Building.zig");
pub const TowerConfig = @import("tables/TowerConfig.zig");
pub const LordGym = @import("tables/LordGym.zig");
pub const LordGymEntrance = @import("tables/LordGymEntrance.zig");
pub const Influence = @import("tables/Influence.zig");
pub const TowerDifficulty = @import("tables/TowerDifficulty.zig");
pub const TowerSeason = @import("tables/TowerSeason.zig");
pub const TowerSeasonReward = @import("tables/TowerSeasonReward.zig");
pub const TowerQuickPass = @import("tables/TowerQuickPass.zig");
pub const TowerTarget = @import("tables/TowerTarget.zig");
pub const BattlePass = @import("tables/BattlePass.zig");
pub const BattlePassReward = @import("tables/BattlePassReward.zig");
pub const BattlePassTask = @import("tables/BattlePassTask.zig");
pub const SheriffZone = @import("tables/SheriffZone.zig");
pub const SheriffAnomaly = @import("tables/SheriffAnomaly.zig");
pub const SheriffClue = @import("tables/SheriffClue.zig");
pub const SheriffCriminal = @import("tables/SheriffCriminal.zig");
pub const SheriffEnding = @import("tables/SheriffEnding.zig");
pub const SheriffProgress = @import("tables/SheriffProgress.zig");
pub const SheriffQuestionCsv = @import("tables/SheriffQuestionCsv.zig");
pub const SheriffQuestionMainCsv = @import("tables/SheriffQuestionMainCsv.zig");
pub const WanderingTrailsZone = @import("tables/WanderingTrailsZone.zig");
pub const WanderingTrailsBranch = @import("tables/WanderingTrailsBranch.zig");
pub const WanderingTrailsFunFact = @import("tables/WanderingTrailsFunFact.zig");
pub const WanderingTrailsBGroup = @import("tables/WanderingTrailsBGroup.zig");
pub const BabelTowerActivity = @import("tables/BabelTowerActivity.zig");
pub const BabelTowerLevel = @import("tables/BabelTowerLevel.zig");
pub const BabelTowerDeTerm = @import("tables/BabelTowerDeTerm.zig");
pub const BabelTowerDeTermMutex = @import("tables/BabelTowerDeTermMutex.zig");
pub const BabelTowerBuff = @import("tables/BabelTowerBuff.zig");
pub const BabelTowerTask = @import("tables/BabelTowerTask.zig");
pub const BabelTowerDailyTask = @import("tables/BabelTowerDailyTask.zig");
pub const BabelTowerDifficulty = @import("tables/BabelTowerDifficulty.zig");
pub const BabelTowerQuick = @import("tables/BabelTowerQuick.zig");
pub const TrialRoleInfo = @import("tables/TrialRoleInfo.zig");
pub const ElementalBoxDefine = @import("tables/ElementalBoxDefine.zig");
pub const ExchangeReward = @import("tables/ExchangeReward.zig");
pub const PlayerExp = @import("tables/PlayerExp.zig");
pub const WorldLevel = @import("tables/WorldLevel.zig");
pub const GuideTutorial = @import("tables/GuideTutorial.zig");
pub const LevelPlayData = @import("tables/LevelPlayData.zig");
pub const LevelPlayNodeData = @import("tables/LevelPlayNodeData.zig");
pub const LevelPlayInfoMappingConfig = @import("tables/LevelPlayInfoMappingConfig.zig");
pub const RewardConfig = @import("tables/RewardConfig.zig");
pub const TimeOfDay = @import("tables/TimeOfDay.zig");
pub const Achievement = @import("tables/Achievement.zig");
pub const AchievementGroup = @import("tables/AchievementGroup.zig");
pub const AchievementStarLevel = @import("tables/AchievementStarLevel.zig");
pub const BuildingUpGradeCurve = @import("tables/BuildingUpGradeCurve.zig");
pub const EntrustRole = @import("tables/EntrustRole.zig");
pub const EntrustRoleLevel = @import("tables/EntrustRoleLevel.zig");
pub const Popularity = @import("tables/Popularity.zig");
pub const RoleDevelopCurve = @import("tables/RoleDevelopCurve.zig");
pub const TrainRoleDialog = @import("tables/TrainRoleDialog.zig");
pub const TrackMoonEntrust = @import("tables/TrackMoonEntrust.zig");
pub const AbyssInst = @import("tables/AbyssInst.zig");
pub const AbyssLittleRole = @import("tables/AbyssLittleRole.zig");
pub const AbyssReward = @import("tables/AbyssReward.zig");
pub const AbyssRoleLevel = @import("tables/AbyssRoleLevel.zig");
pub const AbyssItem = @import("tables/AbyssItem.zig");
pub const AbyssSynthesis = @import("tables/AbyssSynthesis.zig");
pub const AbyssRoleSlot = @import("tables/AbyssRoleSlot.zig");
const AbyssRoom = @import("tables/AbyssRoom.zig");
const AbyssRoute = @import("tables/AbyssRoute.zig");
pub const ActivityLinkage = @import("tables/ActivityLinkage.zig");
pub const ActivityQuestConfig = @import("tables/ActivityQuestConfig.zig");
pub const AdventureTaskChapterV2 = @import("tables/AdventureTaskChapterV2.zig");
pub const AdventureTaskV2 = @import("tables/AdventureTaskV2.zig");
pub const AnniversaryEntrance = @import("tables/AnniversaryEntrance.zig");
pub const Artemis = @import("tables/Artemis.zig");
pub const AvignonStage = @import("tables/AvignonStage.zig");
pub const AvignonTask = @import("tables/AvignonTask.zig");
pub const BlackCoastThemeConfig = @import("tables/BlackCoastThemeConfig.zig");
pub const BlackCoastThemeRewardRe = @import("tables/BlackCoastThemeRewardRe.zig");
pub const BlackCoastThemeStageRe = @import("tables/BlackCoastThemeStageRe.zig");
pub const BlackCoastThemeTaskRe = @import("tables/BlackCoastThemeTaskRe.zig");
pub const BossPilingLevels = @import("tables/BossPilingLevels.zig");
pub const BossPilingTask = @import("tables/BossPilingTask.zig");
pub const BossRushActivity = @import("tables/BossRushActivity.zig");
pub const BossRushBuff = @import("tables/BossRushBuff.zig");
pub const BossRushScore = @import("tables/BossRushScore.zig");
pub const BossRushTaskConfig = @import("tables/BossRushTaskConfig.zig");
pub const CiacconaActivityConfig = @import("tables/CiacconaActivityConfig.zig");
pub const CiacconaActivityReward = @import("tables/CiacconaActivityReward.zig");
pub const CiacconaGalChapter = @import("tables/CiacconaGalChapter.zig");
pub const CiacconaGalChoice = @import("tables/CiacconaGalChoice.zig");
pub const CiacconaGalEnding = @import("tables/CiacconaGalEnding.zig");
pub const CiacconaGalSubEnding = @import("tables/CiacconaGalSubEnding.zig");
pub const CiacconaGalStep = @import("tables/CiacconaGalStep.zig");
pub const CiacconaChapterSlot = @import("tables/CiacconaChapterSlot.zig");
pub const CircumFluenceTask = @import("tables/CircumFluenceTask.zig");
pub const ConsumptiveActivity = @import("tables/ConsumptiveActivity.zig");
pub const ConsumptiveTask = @import("tables/ConsumptiveTask.zig");
pub const CoopRole = @import("tables/CoopRole.zig");
pub const CoopRoleLevel = @import("tables/CoopRoleLevel.zig");
pub const CoopSpReward = @import("tables/CoopSpReward.zig");
pub const CoopTaskConfig = @import("tables/CoopTaskConfig.zig");
pub const CorniceChallenge = @import("tables/CorniceChallenge.zig");
pub const DailyAdventureActivity = @import("tables/DailyAdventureActivity.zig");
pub const DailyAdventurePoint = @import("tables/DailyAdventurePoint.zig");
pub const DailyAdventureTask = @import("tables/DailyAdventureTask.zig");
pub const DangoBrawlActivity = @import("tables/DangoBrawlActivity.zig");
pub const DangoBrawlChallenge = @import("tables/DangoBrawlChallenge.zig");
pub const DangoBrawlReward = @import("tables/DangoBrawlReward.zig");
pub const DangoBrawlRole = @import("tables/DangoBrawlRole.zig");
pub const DangoBrawlScoreReward = @import("tables/DangoBrawlScoreReward.zig");
pub const DangoBrawlRound = @import("tables/DangoBrawlRound.zig");
pub const DangoBrawlLevel = @import("tables/DangoBrawlLevel.zig");
pub const DangoBrawlOpponent = @import("tables/DangoBrawlOpponent.zig");
pub const DangoBrawlItem = @import("tables/DangoBrawlItem.zig");
pub const DangoBrawlProGroup = @import("tables/DangoBrawlProGroup.zig");
pub const DangoBrawlShopEvt = @import("tables/DangoBrawlShopEvt.zig");
const DangoBrawlObjectTemplate = @import("tables/DangoBrawlObjectTemplate.zig");
const DangoBrawlShopRefresh = @import("tables/DangoBrawlShopRefresh.zig");
pub const DangoBrawlItemCompose = @import("tables/DangoBrawlItemCompose.zig");
pub const DangoMonopoly = @import("tables/DangoMonopoly.zig");
pub const DangoMonopolyBoard = @import("tables/DangoMonopolyBoard.zig");
pub const DangoMonopolyGrid = @import("tables/DangoMonopolyGrid.zig");
pub const DangoMonopolyDice = @import("tables/DangoMonopolyDice.zig");
pub const DangoMonopolyTask = @import("tables/DangoMonopolyTask.zig");
pub const DirectTrainActivity = @import("tables/DirectTrainActivity.zig");
pub const DirectTrainMain = @import("tables/DirectTrainMain.zig");
pub const DartLevel = @import("tables/DartLevel.zig");
pub const DartLevelGroup = @import("tables/DartLevelGroup.zig");
pub const DartItem = @import("tables/DartItem.zig");
pub const DropCatchGameplay = @import("tables/DropCatchGameplay.zig");
pub const DropCatchReward = @import("tables/DropCatchReward.zig");
pub const EdgeRunner = @import("tables/EdgeRunner.zig");
pub const EdgeRunnerLordGym = @import("tables/EdgeRunnerLordGym.zig");
pub const EdgeRunnerReward = @import("tables/EdgeRunnerReward.zig");
pub const EdgeRunnerScoreReward = @import("tables/EdgeRunnerScoreReward.zig");
pub const EncircleChallenge = @import("tables/EncircleChallenge.zig");
pub const EncircleChallengeGroup = @import("tables/EncircleChallengeGroup.zig");
pub const ExploreActivityTask = @import("tables/ExploreActivityTask.zig");
pub const FarmGoldActivity = @import("tables/FarmGoldActivity.zig");
pub const FarmGoldDifficulty = @import("tables/FarmGoldDifficulty.zig");
pub const FarmGoldScore = @import("tables/FarmGoldScore.zig");
pub const FeiXuePreheat = @import("tables/FeiXuePreheat.zig");
pub const FishingActivity = @import("tables/FishingActivity.zig");
pub const FishingActivityLimitTask = @import("tables/FishingActivityLimitTask.zig");
pub const FishingActivityMilestone = @import("tables/FishingActivityMilestone.zig");
pub const FishingEntrust = @import("tables/FishingEntrust.zig");
pub const FishingIllustratedReward = @import("tables/FishingIllustratedReward.zig");
pub const FishingItem = @import("tables/FishingItem.zig");
pub const FishingDelivery = @import("tables/FishingDelivery.zig");
pub const FishingPoint = @import("tables/FishingPoint.zig");
pub const FishingPort = @import("tables/FishingPort.zig");
pub const FishingShipSkin = @import("tables/FishingShipSkin.zig");
pub const FishingReputation = @import("tables/FishingReputation.zig");
pub const FishingTech = @import("tables/FishingTech.zig");
pub const FishingTechEffect = @import("tables/FishingTechEffect.zig");
pub const FlagChallengeLevel = @import("tables/FlagChallengeLevel.zig");
pub const FlagChallengeRoleLevel = @import("tables/FlagChallengeRoleLevel.zig");
pub const FlagChallengeTask = @import("tables/FlagChallengeTask.zig");
pub const FlagStronghold = @import("tables/FlagStronghold.zig");
pub const FloroRanchActivity = @import("tables/FloroRanchActivity.zig");
pub const FloroRanchIns = @import("tables/FloroRanchIns.zig");
pub const FloroRanchReward = @import("tables/FloroRanchReward.zig");
pub const FloroRanchTask = @import("tables/FloroRanchTask.zig");
pub const FloroRanchTech = @import("tables/FloroRanchTech.zig");
pub const FormationProperty = @import("tables/FormationProperty.zig");
pub const FunPlayActivityChallenge = @import("tables/FunPlayActivityChallenge.zig");
pub const GatherActivity = @import("tables/GatherActivity.zig");
pub const GiantDeliveryReward = @import("tables/GiantDeliveryReward.zig");
pub const GiantItem = @import("tables/GiantItem.zig");
pub const GiantTotalProgress = @import("tables/GiantTotalProgress.zig");
pub const GolemCrack = @import("tables/GolemCrack.zig");
pub const GuQinActivityTask = @import("tables/GuQinActivityTask.zig");
pub const InfrActivityTask = @import("tables/InfrActivityTask.zig");
pub const ItemInfo = @import("tables/ItemInfo.zig");
pub const KillMonstersScores = @import("tables/KillMonstersScores.zig");
pub const KujiActivity = @import("tables/KujiActivity.zig");
pub const KujiAwardsGroup = @import("tables/KujiAwardsGroup.zig");
pub const KujiQuest = @import("tables/KujiQuest.zig");
pub const KurotatoCharacter = @import("tables/KurotatoCharacter.zig");
pub const KurotatoLevel = @import("tables/KurotatoLevel.zig");
pub const KurotatoLimitAward = @import("tables/KurotatoLimitAward.zig");
pub const KurotatoResAward = @import("tables/KurotatoResAward.zig");
pub const KurotatoScoreAward = @import("tables/KurotatoScoreAward.zig");
pub const LifePointChallenge = @import("tables/LifePointChallenge.zig");
pub const LifePointGroup = @import("tables/LifePointGroup.zig");
pub const LineCrossChallenge = @import("tables/LineCrossChallenge.zig");
pub const LineCrossGroup = @import("tables/LineCrossGroup.zig");
pub const LinkageReward = @import("tables/LinkageReward.zig");
pub const LongShanScoreReward = @import("tables/LongShanScoreReward.zig");
pub const LongShanStage = @import("tables/LongShanStage.zig");
pub const LongShanTask = @import("tables/LongShanTask.zig");
pub const MapLevelExp = @import("tables/MapLevelExp.zig");
pub const MapTravelConfig = @import("tables/MapTravelConfig.zig");
pub const MatchThreeLevel = @import("tables/MatchThreeLevel.zig");
pub const MoraleArea = @import("tables/MoraleArea.zig");
pub const MoraleKeepLevel = @import("tables/MoraleKeepLevel.zig");
pub const MotorDecalQuest = @import("tables/MotorDecalQuest.zig");
pub const MotorDevelopTask = @import("tables/MotorDevelopTask.zig");
pub const MotorFightActivity = @import("tables/MotorFightActivity.zig");
pub const MotorFightItem = @import("tables/MotorFightItem.zig");
pub const MotorFightLevel = @import("tables/MotorFightLevel.zig");
pub const MotorFightMainLevel = @import("tables/MotorFightMainLevel.zig");
pub const MotorFightRole = @import("tables/MotorFightRole.zig");
pub const MotorFightTalent = @import("tables/MotorFightTalent.zig");
pub const MotorFightTask = @import("tables/MotorFightTask.zig");
pub const MotorLinkageQuest = @import("tables/MotorLinkageQuest.zig");
pub const MotorParkour = @import("tables/MotorParkour.zig");
pub const MotorParkourRecord = @import("tables/MotorParkourRecord.zig");
pub const MotorParkourReward = @import("tables/MotorParkourReward.zig");
pub const MotorcycleChallenge = @import("tables/MotorcycleChallenge.zig");
pub const MowTowerLevelsRe = @import("tables/MowTowerLevelsRe.zig");
pub const MowTowerRewardRe = @import("tables/MowTowerRewardRe.zig");
pub const NewPlayerSupV2Trial = @import("tables/NewPlayerSupV2Trial.zig");
pub const NewPlayerSupportActivityV2 = @import("tables/NewPlayerSupportActivityV2.zig");
pub const NewPlayerSupportActiviy = @import("tables/NewPlayerSupportActiviy.zig");
pub const NewPlayerSupportTask = @import("tables/NewPlayerSupportTask.zig");
pub const NewTowerLevel = @import("tables/NewTowerLevel.zig");
pub const NewTowerMedal = @import("tables/NewTowerMedal.zig");
pub const NewTowerParam = @import("tables/NewTowerParam.zig");
pub const NewTowerRole = @import("tables/NewTowerRole.zig");
pub const NewTowerScoreReward = @import("tables/NewTowerScoreReward.zig");
pub const NewTowerSeason = @import("tables/NewTowerSeason.zig");
pub const NewTowerSeasonAward = @import("tables/NewTowerSeasonAward.zig");
pub const NewTowerSeasonSAward = @import("tables/NewTowerSeasonSAward.zig");
pub const NewTowerWave = @import("tables/NewTowerWave.zig");
pub const NewbieCarnivalParam = @import("tables/NewbieCarnivalParam.zig");
pub const NewbieCarnivalTask = @import("tables/NewbieCarnivalTask.zig");
pub const NewbieCourse = @import("tables/NewbieCourse.zig");
pub const NewbieCourseV2 = @import("tables/NewbieCourseV2.zig");
pub const NewbieMainActReward = @import("tables/NewbieMainActReward.zig");
pub const NewbieMainActTab = @import("tables/NewbieMainActTab.zig");
pub const NewbieMainActTask = @import("tables/NewbieMainActTask.zig");
pub const OnlineMotorGlobalTask = @import("tables/OnlineMotorGlobalTask.zig");
pub const OnlineMotorLevel = @import("tables/OnlineMotorLevel.zig");
pub const OnlineMotorLevelTask = @import("tables/OnlineMotorLevelTask.zig");
pub const ParkourChallenge = @import("tables/ParkourChallenge.zig");
pub const PersonProgressCurve = @import("tables/PersonProgressCurve.zig");
pub const PhantomBattleActivity = @import("tables/PhantomBattleActivity.zig");
pub const PhantomBattleBadge = @import("tables/PhantomBattleBadge.zig");
pub const PhantomBattleBadgeReward = @import("tables/PhantomBattleBadgeReward.zig");
pub const PhantomBattleCard = @import("tables/PhantomBattleCard.zig");
pub const PhantomBattleCardReward = @import("tables/PhantomBattleCardReward.zig");
pub const PhantomBattleCardRole = @import("tables/PhantomBattleCardRole.zig");
pub const PhantomBattleChallenge = @import("tables/PhantomBattleChallenge.zig");
pub const PhantomBattleGuide = @import("tables/PhantomBattleGuide.zig");
pub const PhantomBattleGym = @import("tables/PhantomBattleGym.zig");
pub const PhantomBattleMasterLevel = @import("tables/PhantomBattleMasterLevel.zig");
pub const PhantomBattleTask = @import("tables/PhantomBattleTask.zig");
pub const PhantomCollectActivity = @import("tables/PhantomCollectActivity.zig");
pub const PhantomGain = @import("tables/PhantomGain.zig");
pub const PhotoFightActivity = @import("tables/PhotoFightActivity.zig");
pub const PhotoFightActivityGroup = @import("tables/PhotoFightActivityGroup.zig");
pub const PhotoFightReward = @import("tables/PhotoFightReward.zig");
pub const PinballChapterConfig = @import("tables/PinballChapterConfig.zig");
pub const PinballLevelConfig = @import("tables/PinballLevelConfig.zig");
pub const PinballRoleConfig = @import("tables/PinballRoleConfig.zig");
pub const PinballTask = @import("tables/PinballTask.zig");
pub const PreheatSignRe = @import("tables/PreheatSignRe.zig");
pub const RacingBetsGroupMatch = @import("tables/RacingBetsGroupMatch.zig");
pub const RacingBetsLegMatches = @import("tables/RacingBetsLegMatches.zig");
pub const RacingBetsReward = @import("tables/RacingBetsReward.zig");
pub const RacingBetsSeason = @import("tables/RacingBetsSeason.zig");
pub const RealmBetweenArea = @import("tables/RealmBetweenArea.zig");
pub const RealmBetweenChallenge = @import("tables/RealmBetweenChallenge.zig");
pub const RealmBetweenConfig = @import("tables/RealmBetweenConfig.zig");
pub const RealmBetweenLevelExp = @import("tables/RealmBetweenLevelExp.zig");
pub const RealmBetweenPhantomGain = @import("tables/RealmBetweenPhantomGain.zig");
pub const RealmBetweenTask = @import("tables/RealmBetweenTask.zig");
pub const RegressBonusReward = @import("tables/RegressBonusReward.zig");
pub const RegressDisposableReward = @import("tables/RegressDisposableReward.zig");
pub const RegressDoubleDrop = @import("tables/RegressDoubleDrop.zig");
pub const RegressInvestigation = @import("tables/RegressInvestigation.zig");
pub const RegressQuest = @import("tables/RegressQuest.zig");
pub const RegressSignReward = @import("tables/RegressSignReward.zig");
pub const RegressTrialRole = @import("tables/RegressTrialRole.zig");
pub const RhythmRole = @import("tables/RhythmRole.zig");
pub const RhythmShipLevel = @import("tables/RhythmShipLevel.zig");
pub const RhythmShipPlanet = @import("tables/RhythmShipPlanet.zig");
pub const RhythmSubLevel = @import("tables/RhythmSubLevel.zig");
pub const RhythmTask = @import("tables/RhythmTask.zig");
pub const RiskHarvestInst = @import("tables/RiskHarvestInst.zig");
pub const RiskHarvestScoreReward = @import("tables/RiskHarvestScoreReward.zig");
pub const RoadBookArea = @import("tables/RoadBookArea.zig");
pub const RoadBookConfig = @import("tables/RoadBookConfig.zig");
pub const RoadBookLevelExp = @import("tables/RoadBookLevelExp.zig");
pub const RoadBookPhantomGain = @import("tables/RoadBookPhantomGain.zig");
pub const RoadBookTask = @import("tables/RoadBookTask.zig");
pub const RogueResCollection = @import("tables/RogueResCollection.zig");
pub const RogueResEndAward = @import("tables/RogueResEndAward.zig");
pub const RogueSeason = @import("tables/RogueSeason.zig");
pub const RogueWeeklyCycle = @import("tables/RogueWeeklyCycle.zig");
pub const RogueWeeklyReward = @import("tables/RogueWeeklyReward.zig");
pub const RogueWhiteCat = @import("tables/RogueWhiteCat.zig");
pub const RogueWhiteCatBossReward = @import("tables/RogueWhiteCatBossReward.zig");
pub const RogueWhiteCatInst = @import("tables/RogueWhiteCatInst.zig");
pub const RogueWhiteCatReward = @import("tables/RogueWhiteCatReward.zig");
pub const RoleGiftConfig = @import("tables/RoleGiftConfig.zig");
pub const RoleSkinTrialActivity = @import("tables/RoleSkinTrialActivity.zig");
pub const RoleSkinTrialInfo = @import("tables/RoleSkinTrialInfo.zig");
pub const RoleTowerFloor = @import("tables/RoleTowerFloor.zig");
pub const RoleTowerLevel = @import("tables/RoleTowerLevel.zig");
pub const RoleTowerLevelGroup = @import("tables/RoleTowerLevelGroup.zig");
pub const RoleTowerReward = @import("tables/RoleTowerReward.zig");
pub const RoleTowerScoreReward = @import("tables/RoleTowerScoreReward.zig");
pub const RoleTowerStage = @import("tables/RoleTowerStage.zig");
pub const RoleTowerToken = @import("tables/RoleTowerToken.zig");
pub const RoleTrialActivity = @import("tables/RoleTrialActivity.zig");
pub const RoleTrialInfo = @import("tables/RoleTrialInfo.zig");
pub const RoverRogueActivity = @import("tables/RoverRogueActivity.zig");
pub const RoverRogueBless = @import("tables/RoverRogueBless.zig");
pub const RoverRogueIns = @import("tables/RoverRogueIns.zig");
pub const RoverRogueItem = @import("tables/RoverRogueItem.zig");
pub const RoverRogueLoot = @import("tables/RoverRogueLoot.zig");
pub const RoverRogueReward = @import("tables/RoverRogueReward.zig");
pub const RoverRogueRole = @import("tables/RoverRogueRole.zig");
pub const RoverRogueTalentTree = @import("tables/RoverRogueTalentTree.zig");
pub const ScoreReward = @import("tables/ScoreReward.zig");
pub const ScratchCardActivityRe = @import("tables/ScratchCardActivityRe.zig");
pub const ScratchCardRewardRe = @import("tables/ScratchCardRewardRe.zig");
pub const ScratchCardRoundRe = @import("tables/ScratchCardRoundRe.zig");
pub const ScratchCardTimesRe = @import("tables/ScratchCardTimesRe.zig");
pub const SkinRewardActivityReward = @import("tables/SkinRewardActivityReward.zig");
pub const SoarChallenge = @import("tables/SoarChallenge.zig");
pub const SolarSchoolTask = @import("tables/SolarSchoolTask.zig");
pub const SpringFestivalArea = @import("tables/SpringFestivalArea.zig");
pub const SpringFestivalReward = @import("tables/SpringFestivalReward.zig");
pub const SpringFestivalScoreReward = @import("tables/SpringFestivalScoreReward.zig");
pub const SpringFestivalUnlock = @import("tables/SpringFestivalUnlock.zig");
pub const SpringReward = @import("tables/SpringReward.zig");
pub const SpringSign = @import("tables/SpringSign.zig");
pub const SurvivorsLevel = @import("tables/SurvivorsLevel.zig");
pub const SurvivorsRole = @import("tables/SurvivorsRole.zig");
pub const SurvivorsScoreReward = @import("tables/SurvivorsScoreReward.zig");
pub const SurvivorsTalentTree = @import("tables/SurvivorsTalentTree.zig");
pub const SurvivorsTask = @import("tables/SurvivorsTask.zig");
pub const SurvivorsWeapon = @import("tables/SurvivorsWeapon.zig");
pub const TakeWeedsDifficulty = @import("tables/TakeWeedsDifficulty.zig");
pub const TeamParKOurCfg = @import("tables/TeamParKOurCfg.zig");
pub const TeamParKOurReward = @import("tables/TeamParKOurReward.zig");
pub const Tetris = @import("tables/Tetris.zig");
pub const TimePointRewardActivity = @import("tables/TimePointRewardActivity.zig");
pub const TotalTopUpReward = @import("tables/TotalTopUpReward.zig");
pub const TowerDefenceInstance = @import("tables/TowerDefenceInstance.zig");
pub const TowerDefenceReward = @import("tables/TowerDefenceReward.zig");
pub const TowerGuide = @import("tables/TowerGuide.zig");
pub const TrackMoonHandbookReward = @import("tables/TrackMoonHandbookReward.zig");
pub const TrackMoonPhaseActivity = @import("tables/TrackMoonPhaseActivity.zig");
pub const TrackMoonTarget = @import("tables/TrackMoonTarget.zig");
pub const TrapDefenseBaseConfig = @import("tables/TrapDefenseBaseConfig.zig");
pub const TrapDefenseItem = @import("tables/TrapDefenseItem.zig");
pub const TrapDefenseWave = @import("tables/TrapDefenseWave.zig");
pub const TrapDefenseItemShop = @import("tables/TrapDefenseItemShop.zig");
pub const TrapDefenseBdGroup = @import("tables/TrapDefenseBdGroup.zig");
pub const TrapDefenseBuildingType = @import("tables/TrapDefenseBuildingType.zig");
pub const TrapDefenseAuxiliaryType = @import("tables/TrapDefenseAuxiliaryType.zig");
pub const TrapDefenseActivity = @import("tables/TrapDefenseActivity.zig");
pub const TrapDefenseAuxiliary = @import("tables/TrapDefenseAuxiliary.zig");
pub const TrapDefenseBuilding = @import("tables/TrapDefenseBuilding.zig");
pub const TrapDefenseReward = @import("tables/TrapDefenseReward.zig");
pub const TrapDefenseSpecialReward = @import("tables/TrapDefenseSpecialReward.zig");
pub const TrapDefenseTech = @import("tables/TrapDefenseTech.zig");
pub const TravelTask = @import("tables/TravelTask.zig");
pub const TravelTaskArea = @import("tables/TravelTaskArea.zig");
pub const TurntableActivity = @import("tables/TurntableActivity.zig");
pub const TurntableAwards = @import("tables/TurntableAwards.zig");
pub const TurntableInfo = @import("tables/TurntableInfo.zig");
pub const TurntableTask = @import("tables/TurntableTask.zig");
pub const WeeklyFrameAward = @import("tables/WeeklyFrameAward.zig");
pub const WeeklyFrameHelp = @import("tables/WeeklyFrameHelp.zig");
pub const WorldNewJourney = @import("tables/WorldNewJourney.zig");
pub const WorldProgressCurve = @import("tables/WorldProgressCurve.zig");
pub const WuWuTaskPackage = @import("tables/WuWuTaskPackage.zig");
pub const WuWuWeekTask = @import("tables/WuWuWeekTask.zig");
pub const ActivitySign = @import("tables/ActivitySign.zig");
pub const HonamiStoryActivity = @import("tables/HonamiStoryActivity.zig");
pub const HonamiStoryArea = @import("tables/HonamiStoryArea.zig");
pub const HonamiStoryResidentTask = @import("tables/HonamiStoryResidentTask.zig");
pub const HonamiStoryLimitTask = @import("tables/HonamiStoryLimitTask.zig");
pub const HonamiStoryItemCollection = @import("tables/HonamiStoryItemCollection.zig");
pub const HonamiStoryMascot = @import("tables/HonamiStoryMascot.zig");
pub const HonamiStoryScoreReward = @import("tables/HonamiStoryScoreReward.zig");
pub const HonamiStoryTalent = @import("tables/HonamiStoryTalent.zig");
pub const HonamiStoryTopTower = @import("tables/HonamiStoryTopTower.zig");
pub const HonamiStoryBackPack = @import("tables/HonamiStoryBackPack.zig");
pub const HonamiStoryAreaTask = @import("tables/HonamiStoryAreaTask.zig");
pub const HonamiStoryDangerLevel = @import("tables/HonamiStoryDangerLevel.zig");
pub const HonamiStoryLifeSupport = @import("tables/HonamiStoryLifeSupport.zig");
pub const HonamiStoryItem = @import("tables/HonamiStoryItem.zig");
pub const HonamiStoryEquip = @import("tables/HonamiStoryEquip.zig");
pub const HonamiStoryWeapon = @import("tables/HonamiStoryWeapon.zig");
pub const HonamiStoryWeaponSuit = @import("tables/HonamiStoryWeaponSuit.zig");
pub const HonamiStoryWeaponSlot = @import("tables/HonamiStoryWeaponSlot.zig");
pub const HonamiStoryRoleGrowth = @import("tables/HonamiStoryRoleGrowth.zig");
pub const HonamiStoryMonsterGrowth = @import("tables/HonamiStoryMonsterGrowth.zig");
pub const HonamiStoryBuffTemp = @import("tables/HonamiStoryBuffTemp.zig");
pub const HonamiStoryBuffTempLibrary = @import("tables/HonamiStoryBuffTempLibrary.zig");
pub const HonamiStoryProp = @import("tables/HonamiStoryProp.zig");
pub const HonamiStoryPropLibrary = @import("tables/HonamiStoryPropLibrary.zig");
pub const HonamiStoryPluginBoxItem = @import("tables/HonamiStoryPluginBoxItem.zig");
pub const HonamiStoryPollution = @import("tables/HonamiStoryPollution.zig");
pub const HonamiStoryRandomLevelPlay = @import("tables/HonamiStoryRandomLevelPlay.zig");
pub const HonamiStoryOutDialog = @import("tables/HonamiStoryOutDialog.zig");
pub const HonamiStoryPluginSlot = @import("tables/HonamiStoryPluginSlot.zig");
pub const DollGrabItemsCsv = @import("tables/DollGrabItemsCsv.zig");
pub const DollGrabItemComboCsv = @import("tables/DollGrabItemComboCsv.zig");
pub const DollGrabMachineHelpInfo = @import("tables/DollGrabMachineHelpInfo.zig");
pub const DiceGameActivity = @import("tables/DiceGameActivity.zig");
pub const DiceGameDice = @import("tables/DiceGameDice.zig");
pub const DiceGameBadge = @import("tables/DiceGameBadge.zig");
pub const DiceGameCoreBadge = @import("tables/DiceGameCoreBadge.zig");
pub const DiceGameWeather = @import("tables/DiceGameWeather.zig");
pub const DiceGamePreset = @import("tables/DiceGamePreset.zig");
pub const DiceGameNpc = @import("tables/DiceGameNpc.zig");
pub const DiceGameDungeonGroup = @import("tables/DiceGameDungeonGroup.zig");
pub const ArchipelagoConfig = @import("tables/ArchipelagoConfig.zig");
pub const ArchipelagoArea = @import("tables/ArchipelagoArea.zig");
pub const ArchipelagoTask = @import("tables/ArchipelagoTask.zig");
pub const ArchipelagoChallenge = @import("tables/ArchipelagoChallenge.zig");
pub const ArchipelagoLevelExp = @import("tables/ArchipelagoLevelExp.zig");
pub const MechaSynActivity = @import("tables/MechaSynActivity.zig");
pub const MechaSyncLevels = @import("tables/MechaSyncLevels.zig");
pub const MechaSyncTask = @import("tables/MechaSyncTask.zig");
pub const MechaSyncRate = @import("tables/MechaSyncRate.zig");
pub const MechaScoreConfig = @import("tables/MechaScoreConfig.zig");
pub const MechaScoreMultiplierConfig = @import("tables/MechaScoreMultiplierConfig.zig");
pub const MechaAttr = @import("tables/MechaAttr.zig");
pub const TrialMecha = @import("tables/TrialMecha.zig");
pub const TrialMechaPart = @import("tables/TrialMechaPart.zig");
pub const GeographLevel = @import("tables/GeographLevel.zig");
pub const MainlineRewardActivity = @import("tables/MainlineRewardActivity.zig");
pub const MainlineRewardActivityReward = @import("tables/MainlineRewardActivityReward.zig");
pub const DiceGameRank = @import("tables/DiceGameRank.zig");
pub const InfrV2Reward = @import("tables/InfrV2Reward.zig");
pub const RedNameMonsterActivity = @import("tables/RedNameMonsterActivity.zig");
pub const RedNameArea = @import("tables/RedNameArea.zig");
pub const RedNameBoss = @import("tables/RedNameBoss.zig");
pub const RedNameMonster = @import("tables/RedNameMonster.zig");

/// Only the keys the ported quest/progression code reads. 4.0's
/// CommonParam.json is a flat key map, so an unknown key is ignored rather
/// than a missing table.
pub const CommonParam = struct {
    player_max_level: i32 = 0,
    world_level_change_cd: i64 = 0,
    world_level_change_conditon_level: i32 = 0,
    init_area_id: i32 = 0,
    default_area_id: i32 = 0,
    default_single_map_id: i32 = 0,
    default_name_prefix: []const u8 = "",
    default_background_card: i32 = 0,
    initial_role: []const i32 = &.{},
    initial_female_formation: []const i32 = &.{},
    initial_male_formation: []const i32 = &.{},
    initial_female_icon: i32 = 0,
    initial_male_icon: i32 = 0,
    initial_phantom: []const u8 = "",
    AdviceDefaultShowSetting: bool = true,
    world_team_member: i32 = 0,
    CalabashExpItemId: i32 = 0,
    MechaExpItemId: i32 = 0,
    MechaSkillPointItemId: i32 = 0,
    // Sailing reputation exp is the stack count of this item (3.8 client:
    // FishingModel.GetFishingReputationLevelByItemCount over FishingReputation).
    FishingSailingExpItemId: i32 = 0,
    MotorExpItemId: i32 = 0,
    MotorcycleSingleStrengthValue: i32 = 0,
    MotorExpMonsterDropDailyLimit: i32 = 0,
    renew_energy_timespan: i64 = 0,
    renew_energy_limit: i32 = 0,
    store_energy_timespan: i64 = 0,
    store_energy_limit: i32 = 0,
    MonthCardDailyItemId: i32 = 0,
    MonthCardDailyItemCount: i32 = 0,
    MonthCardMaxDays: i32 = 0,
    MonthCardItemId: i32 = 0,
    MonthCardPayItemId: i32 = 0,
    LivenessTaskCount: i32 = 0,
    LivenessItemId: i32 = 0,
    MailBindReward: i32 = 0,
    MailBindRewardCloseDay: i64 = 0,
    charge_energy_limit: i32 = 0,
    PhantomRefiningCount: i32 = 0,
    PhantomRefiningMaxCount: i32 = 0,
    PhantomExpReturnRatio: std.json.Value = .null,
    PhantomDirectRefiningQuality: i32 = 0,
    PhantomDirectRefiningWeekTimes: i32 = 0,
    PhantomDirectRefiningFetterUnlockCost: []const i32 = &.{},
    PhantomTotalCost: i32 = 0,
    PhantomEquipGroupCount: i32 = 0,
    PhantomSettingFilterMaxCount: i32 = 0,
    PhantomSettingNameLength: i32 = 0,
    PhBaPlanCostTypeMaxCount: i32 = 0,
    PhBaPlanCodeMinCount: i32 = 0,
    PhBaPlanCodeMaxCount: i32 = 0,
    ShopSinglePurchaseLimit: i32 = 0,
    PowerId: i32 = 0,
    OverPowerShopItem: i32 = 0,
    MultiExchangeInstType: []const i32 = &.{},
    MultiExchangeCount: []const i32 = &.{},
    MultiRewardLevelInstType: []const i32 = &.{},
    WeekInstanceType: i32 = 0,
    WeeklyChallengeScoreId: i32 = 0,
    BattlePassSettleMail: i32 = 0,
    BattlePassSettleMailMaxTime: i32 = 0,
    MonthCardRewardId: i32 = 0,
    AvailableMainPhantomCost: []const i32 = &.{},
    OneCostPhantomRecommendProLimit: []const i32 = &.{},
    ThreeCostPhantomRecommendProLimit: []const i32 = &.{},
    FourCostPhantomRecommendProLimit: []const i32 = &.{},
    MainPhantomRecommendCount: i32 = 0,
    CostCombinationRecommendCount: i32 = 0,
    DangoMonopolyDiceItemId: i32 = 0,
    MoonFiestaEnergyItemId: i32 = 0,
    MoonFiestaCoinItemId: i32 = 0,
    MoonFiestaWishItemId: i32 = 0,
    MoonFiestaPopularityItemId: i32 = 0,
    MoonFiestaTokenItemId: i32 = 0,
    MoonChasingRoleCharacterMax: i32 = 0,
    MoonChasingEntrustScoreMax: i32 = 0,
    MoonChasingGoldFixValue: i32 = 0,
    MoonChasingWishFixValue: i32 = 0,
    MoonFiestaEntrustNum: i32 = 0,
    MoonFiestaEntrustResultDiff: i32 = 0,
};

pub const GameplayTagParentTable = Table(GameplayTagParent, "Id");
pub const GameplayTagRemapTable = Table(GameplayTagRemap, "RawId");

arena: ArenaAllocator,
common_params: CommonParam = .{},
role_info: Table(RoleInfo, "Id"),
role_be_hit_map: Table(RoleBeHitMap, "Id"),
main_role_config: Table(MainRoleConfig, "Id"),
base_property: Table(BaseProperty, "Id"),
function_condition: Table(FunctionCondition, "FunctionId"),
role_property_growth: Table(RolePropertyGrowth, "Id"),
monster_property_growth: Table(MonsterPropertyGrowth, "Id"),
monster_info: Table(MonsterInfo, "Id"),
monster_handbook: Table(MonsterHandBook, "Id"),
photograph_handbook: Table(PhotographHandBook, "Id"),
phantom_handbook: Table(PhantomHandBook, "Id"),
geography_handbook: Table(GeographyHandBook, "Id"),
animal_handbook: Table(AnimalHandBook, "Id"),
item_handbook: Table(ItemHandBook, "Id"),
chip_handbook: Table(ChipHandBook, "Id"),
noun_handbook: Table(NounHandBook, "Id"),
explore_progress: Table(ExploreProgress, "Id"),
instance_dungeon: Table(InstanceDungeon, "Id"),
dart_level: Table(DartLevel, "Id"),
dart_level_group: Table(DartLevelGroup, "Id"),
dart_item: Table(DartItem, "Id"),
buff: Table(Buff, "Id"),
summon_cfg: Table(SummonCfg, "Id"),
model_config_preload: Table(ModelConfigPreload, "Id"),
character_part_config: Table(CharacterPartConfig, "ModelId"),
gameplay_tag_parent: GameplayTagParentTable,
gameplay_tag_remap: GameplayTagRemapTable,
battle_tag: Table(BattleTag, "Id"),
blueprint_config: Table(BlueprintConfig, "Id"),
role_skin: Table(RoleSkin, "Id"),
fly_skin_config: Table(FlySkinConfig, "Id"),
weapon_skin: Table(WeaponSkin, "Id"),
ornament: Table(Ornament, "Id"),
template_config: Table(TemplateConfig, "Id"),
explore_tools: Table(ExploreTools, "PhantomSkillId"),
weapon_conf: Table(WeaponConf, "ItemId"),
weapon_base_attributes: Table(WeaponBaseAttributes, "ItemId"),
weapon_property_growth: Table(WeaponPropertyGrowth, "Id"),
weapon_reson: Table(WeaponReson, "Id"),
weapon_exp_item: Table(WeaponExpItem, "Id"),
weapon_level: Table(WeaponLevel, "Id"),
weapon_breach: Table(WeaponBreach, "Id"),
role_breach: Table(RoleBreach, "Id"),
role_exp_item: Table(RoleExpItem, "Id"),
role_level_consume: Table(RoleLevelConsume, "Id"),
skill_level: Table(SkillLevel, "Id"),
skill_description: Table(SkillDescription, "Id"),
level_entity_config: Table(LevelEntityConfig, "EntityId"),
damage: Table(Damage, "Id"),
area: Table(Area, "AreaId"),
infr_v2_tree_build: Table(InfrV2TreeBuild, "Id"),
infr_road_build: Table(InfrRoadBuild, "Id"),
teleporter: Table(Teleporter, "Id"),
activity: Table(Activity, "Id"),
shop_info: Table(ShopInfo, "Id"),
shop_fixed: Table(ShopFixed, "Id"),
loading_level_area: Table(LoadingLevelArea, "Id"),
map_fog: Table(MapFog, "Fog"),
multi_map: Table(MultiMap, "Id"),
map_block_info: Table(MapBlockInfo, "BlockId"),
explore_progress_reward: Table(ExploreProgressReward, "Id"),
explore_reward: Table(ExploreReward, "Id"),
explore_score: Table(ExploreScore, "Area"),
flow: Table(Flow, "Id"),
skill: Table(Skill, "Id"),
skill_tree: Table(SkillTree, "Id"),
resonant_chain: Table(ResonantChain, "Id"),
rogue_res_buff: Table(RogueResCharacterBuff, "Id"),
honami_story_effect: Table(HonamiStoryEffect, "Id"),
combo_teaching: Table(ComboTeaching, "Id"),
entity_skill_preload: Table(EntitySkillPreload, "Id"),
common_skill_preload: Table(CommonSkillPreload, "Id"),
favor_word: Table(FavorWord, "Id"),
favor_story: Table(FavorStory, "Id"),
favor_goods: Table(FavorGoods, "Id"),
favor_level: Table(FavorLevel, "Level"),
popularity: Table(Popularity, "Id"),
role_develop_curve: Table(RoleDevelopCurve, "Id"),
train_role_dialog: Table(TrainRoleDialog, "Id"),
motion: Table(Motion, "Id"),
guide_group: Table(GuideGroup, "Id"),
adventure_task: Table(AdventureTask, "Id"),
adventure_task_chapter: Table(AdventureTaskChapter, "Id"),
    record_config: Table(RecordConfig, "Id"),
    record_condition: Table(RecordCondition, "TypeId"),
monster_detection: Table(MonsterDetection, "Id"),
dungeon_detection: Table(DungeonDetection, "Id"),
silent_area_detection: Table(SilentAreaDetection, "Id"),
detection_text: Table(DetectionText, "Id"),
char_init_info: Table(CharacterInitInfo, "RoleId"),
skill_branch_buff: Table(SkillBranchBuff, "BranchId"),
phonograph_album: Table(PhonographAlbum, "Id"),
phonograph_music: Table(PhonographMusic, "Id"),
background_card: Table(BackgroundCard, "Id"),
player_head_re: Table(PlayerHeadRe, "Id"),
player_title: Table(PlayerTitle, "Id"),
motor_tech_tree: Table(MotorTechTree, "Id"),
motor_scene: Table(MotorScene, "Id"),
motor_lvl: Table(MotorLvl, "Level"),
motor_tech: Table(MotorTech, "Id"),
motor_tech_lv: Table(MotorTechLv, "Id"),
motor_task: Table(MotorTask, "Id"),
motor_skin: Table(MotorSkin, "Id"),
motor_sticker: Table(MotorSticker, "Id"),
motor_sticker_part: Table(MotorStickerPart, "Id"),
motor_load_project: Table(MotorLoadProject, "Id"),
motor_general_preview: Table(MotorGeneralPreview, "Id"),
motor_decal_ip: Table(MotorDecalIp, "Id"),
motor_linkage_ip: Table(MotorLinkageIp, "Id"),
motor_frame: Table(MotorFrame, "Id"),
motor_decorations: Table(MotorDecorations, "Id"),
motor_decorations_part: Table(MotorDecorationsPart, "Id"),
gacha: Table(Gacha, "Id"),
gacha_pool: Table(GachaPool, "Id"),
gacha_view_info: Table(GachaViewInfo, "Id"),
gacha_texture_info: Table(GachaTextureInfo, "Id"),
ai_state_machine_config: Table(AiStateMachineConfig, "Id"),
ai_base: Table(AiBase, "Id"),
phantom_item: Table(PhantomItem, "ItemId"),
phantom_skill: Table(PhantomSkill, "PhantomSkillId"),
phantom_summon_group: Table(PhantomSummonGroup, "Id"),
phantom_fetter: Table(PhantomFetter, "Id"),
phantom_fetter_group: Table(PhantomFetterGroup, "Id"),
phantom_direct_refining: Table(PhantomDirectRefining, "Id"),
refine_recommend: Table(RefineRecommend, "Id"),
phantom_manage_plan_config: Table(PhantomManagePlanConfig, "Id"),
phantom_manage_plan_v2: Table(PhantomManagePlanV2, "Id"),
phantom_main_property: Table(PhantomMainProperty, "Id"),
phantom_main_prop_item: Table(PhantomMainPropItem, "Id"),
phantom_sub_property: Table(PhantomSubProperty, "Id"),
phantom_rarity: Table(PhantomRarity, "Rare"),
phantom_recommend: Table(PhantomRecommend, "RoleId"),
phantom_quality: Table(PhantomQuality, "Quality"),
phantom_growth: Table(PhantomGrowth, "Id"),
phantom_level: Table(PhantomLevel, "Id"),
phantom_exp_item: Table(PhantomExpItem, "ItemId"),
phantom_vice_polish_config: Table(PhantomVicePolishConfig, "PropCount"),
calabash_level: Table(CalabashLevel, "Level"),
calabash_develop_reward: Table(CalabashDevelopReward, "MonsterId"),
calabash_develop_condition: Table(CalabashDevelopCondition, "Id"),
calabash_skin: Table(CalabashSkin, "Id"),
drop_package: Table(DropPackage, "Id"),
dragon_pool: Table(DragonPool, "Id"),
dark_coast_delivery: Table(DarkCoastDelivery, "Id"),
mecha_model: Table(MechaModel, "Id"),
mecha_part: Table(MechaPart, "Id"),
mecha_part_type: Table(MechaPartType, "Id"),
mecha_preset: Table(MechaPreset, "Id"),
mecha_preset_part: Table(MechaPresetPart, "Id"),
mecha_dye_color: Table(MechaDyeColor, "Id"),
mecha_dye_zone: Table(MechaDyeZone, "Id"),
mecha_level: Table(MechaLevel, "Id"),
mecha_model_stunt_info: Table(MechaModelStuntInfo, "Id"),
mecha_dynamic_stunt: Table(MechaDynamicStunt, "Id"),
mecha_property_growth: Table(MechaPropertyGrowth, "Id"),
mecha_scene: Table(MechaScene, "Id"),
quest: Table(Quest, "Id"),
exchange_reward: Table(ExchangeReward, "Id"),
player_exp: Table(PlayerExp, "PlayerLevel"),
world_level: Table(WorldLevel, "Id"),
quest_data: Table(QuestData, "QuestId"),
quest_tree_node: Table(QuestTreeNode, "Id"),
quest_tree_node_unlock: Table(QuestTreeNodeUnlock, "Id"),
quest_tree_chapter: Table(QuestTreeChapter, "Id"),
quest_branch_config: Table(QuestBranchConfig, "Id"),
quest_branch_page_config: Table(QuestBranchPageConfig, "Id"),
quest_branch_component_group: Table(QuestBranchComponentGroup, "Id"),
quest_time_point_config: Table(QuestTimePointConfig, "Id"),
quest_review_entry: Table(QuestReviewEntry, "Id"),
quest_review_tab: Table(QuestReviewTab, "Id"),
quest_review_tree: Table(QuestReviewTree, "Id"),
quest_review_line: Table(QuestReviewLine, "Id"),
quest_review_node: Table(QuestReviewNode, "Id"),
plot_type: Table(PlotType, "Id"),
condition: Table(Condition, "Id"),
condition_group: Table(ConditionGroup, "Id"),
building: Table(Building, "Id"),
tower_config: Table(TowerConfig, "Id"),
lord_gym: Table(LordGym, "Id"),
lord_gym_entrance: Table(LordGymEntrance, "Id"),
influence: Table(Influence, "Id"),
tower_difficulty: Table(TowerDifficulty, "Difficulty"),
tower_season: Table(TowerSeason, "Id"),
tower_season_reward: Table(TowerSeasonReward, "Id"),
tower_quick_pass: Table(TowerQuickPass, "Id"),
tower_target: Table(TowerTarget, "Id"),
battle_pass: Table(BattlePass, "Id"),
battle_pass_reward: Table(BattlePassReward, "Level"),
battle_pass_task: Table(BattlePassTask, "TaskId"),
guide_tutorial: Table(GuideTutorial, "Id"),
level_play_data: Table(LevelPlayData, "LevelPlayId"),
level_play_nodes: Table(LevelPlayNodeData, "Key"),
level_play_mapping: Table(LevelPlayInfoMappingConfig, "Id"),
reward_config: Table(RewardConfig, "Id"),
time_of_day: Table(TimeOfDay, "Id"),
achievement: Table(Achievement, "Id"),
achievement_group: Table(AchievementGroup, "Id"),
achievement_star_level: Table(AchievementStarLevel, "Level"),
building_up_grade_curve: Table(BuildingUpGradeCurve, "Id"),
entrust_role: Table(EntrustRole, "Id"),
entrust_role_level: Table(EntrustRoleLevel, "Id"),
track_moon_entrust: Table(TrackMoonEntrust, "Id"),
instance_dungeon_entrance: Table(InstanceDungeonEntrance, "Id"),
instance_enter_control: Table(InstanceEnterControl, "Id"),
exchange_shared: Table(ExchangeShared, "Id"),
month_card_content: Table(MonthCardContent, "Id"),
photo_memory_collect: Table(PhotoMemoryCollect, "Id"),
photo_memory_topic: Table(PhotoMemoryTopic, "Id"),
role_dev_pros_list: Table(RoleDevProsList, "Id"),
role_dev_pros_project: Table(RoleDevProsProject, "Id"),
weather_switch: Table(WeatherSwitch, "Id"),
pay: Table(Pay, "Id"),
pay_item: Table(PayItem, "Id"),
pay_shop: Table(PayShop, "Id"),
pay_shop_tab: Table(PayShopTab, "TabId"),
pay_shop_recommend: Table(PayShopRecommend, "Id"),
pay_gift: Table(PayGift, "Id"),
forge_formula: Table(ForgeFormula, "Id"),
forge_skill: Table(ForgeSkill, "Id"),
item_exchange_content: Table(ItemExchangeContent, "ItemId"),
item_exchange_limit: Table(ItemExchangeLimit, "ItemId"),
liveness: Table(Liveness, "Id"),
liveness_task: Table(LivenessTask, "TaskId"),
slash_and_tower_cfg: Table(SlashAndTowerCfg, "Id"),
slash_and_tower_reward: Table(SlashAndTowerReward, "Id"),
slash_and_tower_season: Table(SlashAndTowerSeason, "Id"),
slash_tower_stage_info: Table(SlashTowerStageInfo, "Id"),
sheriff_zone: Table(SheriffZone, "Id"),
sheriff_anomaly: Table(SheriffAnomaly, "Id"),
sheriff_criminal: Table(SheriffCriminal, "Id"),
sheriff_clue: Table(SheriffClue, "Id"),
sheriff_progress: Table(SheriffProgress, "Id"),
sheriff_ending: Table(SheriffEnding, "Id"),
sheriff_question_csv: Table(SheriffQuestionCsv, "Id"),
sheriff_question_main_csv: Table(SheriffQuestionMainCsv, "Id"),
wandering_trails_zone: Table(WanderingTrailsZone, "Id"),
wandering_trails_branch: Table(WanderingTrailsBranch, "Id"),
wandering_trails_fun_fact: Table(WanderingTrailsFunFact, "Id"),
wandering_trails_b_group: Table(WanderingTrailsBGroup, "Id"),
babel_tower_activity: Table(BabelTowerActivity, "ActivityId"),
babel_tower_level: Table(BabelTowerLevel, "Id"),
babel_tower_de_term: Table(BabelTowerDeTerm, "Id"),
babel_tower_de_term_mutex: Table(BabelTowerDeTermMutex, "Id"),
babel_tower_buff: Table(BabelTowerBuff, "Id"),
babel_tower_task: Table(BabelTowerTask, "TaskId"),
babel_tower_daily_task: Table(BabelTowerDailyTask, "TaskId"),
babel_tower_difficulty: Table(BabelTowerDifficulty, "Id"),
babel_tower_quick: Table(BabelTowerQuick, "Id"),
trial_role_info: Table(TrialRoleInfo, "Id"),
elemental_box_define: Table(ElementalBoxDefine, "Id"),
    abyss_inst: Table(AbyssInst, "Id"),
    abyss_little_role: Table(AbyssLittleRole, "Id"),
    abyss_reward: Table(AbyssReward, "Id"),
    abyss_role_level: Table(AbyssRoleLevel, "Id"),
    abyss_item: Table(AbyssItem, "Id"),
    abyss_synthesis: Table(AbyssSynthesis, "Id"),
    abyss_role_slot: Table(AbyssRoleSlot, "Id"),
    abyss_room: Table(AbyssRoom, "Id"),
    abyss_route: Table(AbyssRoute, "Id"),
    activity_linkage: Table(ActivityLinkage, "Id"),
    activity_quest_config: Table(ActivityQuestConfig, "Id"),
    adventure_task_chapter_v2: Table(AdventureTaskChapterV2, "Id"),
    adventure_task_v2: Table(AdventureTaskV2, "Id"),
    anniversary_entrance: Table(AnniversaryEntrance, "Id"),
    artemis: Table(Artemis, "Id"),
    avignon_stage: Table(AvignonStage, "Id"),
    avignon_task: Table(AvignonTask, "TaskId"),
    black_coast_theme_config: Table(BlackCoastThemeConfig, "ActivityId"),
    black_coast_theme_reward_re: Table(BlackCoastThemeRewardRe, "Id"),
    black_coast_theme_stage_re: Table(BlackCoastThemeStageRe, "Id"),
    black_coast_theme_task_re: Table(BlackCoastThemeTaskRe, "TaskId"),
    boss_piling_levels: Table(BossPilingLevels, "Id"),
    boss_piling_task: Table(BossPilingTask, "Id"),
    boss_rush_activity: Table(BossRushActivity, "Id"),
    boss_rush_buff: Table(BossRushBuff, "Id"),
    boss_rush_score: Table(BossRushScore, "Id"),
    boss_rush_task_config: Table(BossRushTaskConfig, "ActivityId"),
    ciaccona_activity_config: Table(CiacconaActivityConfig, "Id"),
    ciaccona_activity_reward: Table(CiacconaActivityReward, "Id"),
    ciaccona_gal_chapter: Table(CiacconaGalChapter, "Id"),
    ciaccona_gal_choice: Table(CiacconaGalChoice, "Id"),
    ciaccona_gal_ending: Table(CiacconaGalEnding, "Id"),
    ciaccona_gal_sub_ending: Table(CiacconaGalSubEnding, "Id"),
    ciaccona_gal_step: Table(CiacconaGalStep, "Id"),
    ciaccona_chapter_slot: Table(CiacconaChapterSlot, "Id"),
    circum_fluence_task: Table(CircumFluenceTask, "Id"),
    consumptive_activity: Table(ConsumptiveActivity, "Id"),
    consumptive_task: Table(ConsumptiveTask, "Id"),
    coop_role: Table(CoopRole, "Id"),
    coop_role_level: Table(CoopRoleLevel, "Id"),
    coop_sp_reward: Table(CoopSpReward, "Id"),
    coop_task_config: Table(CoopTaskConfig, "Id"),
    cornice_challenge: Table(CorniceChallenge, "Id"),
    daily_adventure_activity: Table(DailyAdventureActivity, "ActivityId"),
    daily_adventure_point: Table(DailyAdventurePoint, "Id"),
    daily_adventure_task: Table(DailyAdventureTask, "TaskId"),
    dango_brawl_activity: Table(DangoBrawlActivity, "ActivityId"),
    dango_brawl_challenge: Table(DangoBrawlChallenge, "Id"),
    dango_brawl_reward: Table(DangoBrawlReward, "Id"),
    dango_brawl_role: Table(DangoBrawlRole, "Id"),
    dango_brawl_score_reward: Table(DangoBrawlScoreReward, "Id"),
    dango_brawl_round: Table(DangoBrawlRound, "Id"),
    dango_brawl_level: Table(DangoBrawlLevel, "Id"),
    dango_brawl_opponent: Table(DangoBrawlOpponent, "Id"),
    dango_brawl_item: Table(DangoBrawlItem, "Id"),
    dango_brawl_pro_group: Table(DangoBrawlProGroup, "Id"),
    dango_brawl_shop_evt: Table(DangoBrawlShopEvt, "Id"),
    dango_brawl_object_template: Table(DangoBrawlObjectTemplate, "Id"),
    dango_brawl_shop_refresh: Table(DangoBrawlShopRefresh, "Id"),
    dango_brawl_item_compose: Table(DangoBrawlItemCompose, "Id"),
    dango_monopoly: Table(DangoMonopoly, "ActivityId"),
    dango_monopoly_board: Table(DangoMonopolyBoard, "BoardId"),
    dango_monopoly_dice: Table(DangoMonopolyDice, "DiceNum"),
    dango_monopoly_grid: Table(DangoMonopolyGrid, "Id"),
    dango_monopoly_task: Table(DangoMonopolyTask, "TaskId"),
    direct_train_activity: Table(DirectTrainActivity, "Id"),
    direct_train_main: Table(DirectTrainMain, "ActivityId"),
    drop_catch_gameplay: Table(DropCatchGameplay, "Id"),
    drop_catch_reward: Table(DropCatchReward, "Id"),
    edge_runner: Table(EdgeRunner, "Id"),
    edge_runner_lord_gym: Table(EdgeRunnerLordGym, "Id"),
    edge_runner_reward: Table(EdgeRunnerReward, "Id"),
    edge_runner_score_reward: Table(EdgeRunnerScoreReward, "Id"),
    encircle_challenge: Table(EncircleChallenge, "Id"),
    encircle_challenge_group: Table(EncircleChallengeGroup, "Id"),
    explore_activity_task: Table(ExploreActivityTask, "TaskId"),
    farm_gold_activity: Table(FarmGoldActivity, "Id"),
    farm_gold_difficulty: Table(FarmGoldDifficulty, "Id"),
    farm_gold_score: Table(FarmGoldScore, "Id"),
    fei_xue_preheat: Table(FeiXuePreheat, "Id"),
    fishing_activity: Table(FishingActivity, "ActivityId"),
    fishing_activity_limit_task: Table(FishingActivityLimitTask, "ActivityId"),
    fishing_activity_milestone: Table(FishingActivityMilestone, "Id"),
    fishing_entrust: Table(FishingEntrust, "Id"),
    fishing_illustrated_reward: Table(FishingIllustratedReward, "Id"),
    fishing_item: Table(FishingItem, "Id"),
    fishing_delivery: Table(FishingDelivery, "Id"),
    fishing_point: Table(FishingPoint, "Id"),
    fishing_port: Table(FishingPort, "Id"),
    fishing_ship_skin: Table(FishingShipSkin, "Id"),
    fishing_reputation: Table(FishingReputation, "Level"),
    fishing_tech: Table(FishingTech, "Id"),
    fishing_tech_effect: Table(FishingTechEffect, "Id"),
    flag_challenge_level: Table(FlagChallengeLevel, "Id"),
    flag_challenge_role_level: Table(FlagChallengeRoleLevel, "Id"),
    flag_challenge_task: Table(FlagChallengeTask, "Id"),
    flag_stronghold: Table(FlagStronghold, "Id"),
    floro_ranch_activity: Table(FloroRanchActivity, "Id"),
    floro_ranch_ins: Table(FloroRanchIns, "Id"),
    floro_ranch_reward: Table(FloroRanchReward, "Id"),
    floro_ranch_task: Table(FloroRanchTask, "Id"),
    floro_ranch_tech: Table(FloroRanchTech, "Id"),
    formation_property: Table(FormationProperty, "Id"),
    fun_play_activity_challenge: Table(FunPlayActivityChallenge, "Id"),
    gather_activity: Table(GatherActivity, "Id"),
    giant_delivery_reward: Table(GiantDeliveryReward, "Id"),
    giant_item: Table(GiantItem, "Id"),
    giant_total_progress: Table(GiantTotalProgress, "Id"),
    golem_crack: Table(GolemCrack, "Id"),
    gu_qin_activity_task: Table(GuQinActivityTask, "Id"),
    infr_activity_task: Table(InfrActivityTask, "TaskId"),
    item_info: Table(ItemInfo, "Id"),
    kill_monsters_scores: Table(KillMonstersScores, "Id"),
    kuji_activity: Table(KujiActivity, "ActivityId"),
    kuji_awards_group: Table(KujiAwardsGroup, "Id"),
    kuji_quest: Table(KujiQuest, "Id"),
    kurotato_character: Table(KurotatoCharacter, "Id"),
    kurotato_level: Table(KurotatoLevel, "Id"),
    kurotato_limit_award: Table(KurotatoLimitAward, "Id"),
    kurotato_res_award: Table(KurotatoResAward, "Id"),
    kurotato_score_award: Table(KurotatoScoreAward, "Id"),
    life_point_challenge: Table(LifePointChallenge, "Id"),
    life_point_group: Table(LifePointGroup, "GroupId"),
    line_cross_challenge: Table(LineCrossChallenge, "Id"),
    line_cross_group: Table(LineCrossGroup, "GroupId"),
    linkage_reward: Table(LinkageReward, "Id"),
    long_shan_score_reward: Table(LongShanScoreReward, "Id"),
    long_shan_stage: Table(LongShanStage, "Id"),
    long_shan_task: Table(LongShanTask, "TaskId"),
    map_level_exp: Table(MapLevelExp, "Id"),
    map_travel_config: Table(MapTravelConfig, "ActivityId"),
    match_three_level: Table(MatchThreeLevel, "Id"),
    morale_area: Table(MoraleArea, "Id"),
    morale_keep_level: Table(MoraleKeepLevel, "Level"),
    motor_decal_quest: Table(MotorDecalQuest, "TaskId"),
    motor_develop_task: Table(MotorDevelopTask, "ActivityId"),
    motor_fight_activity: Table(MotorFightActivity, "Id"),
    motor_fight_item: Table(MotorFightItem, "Id"),
    motor_fight_level: Table(MotorFightLevel, "Id"),
    motor_fight_main_level: Table(MotorFightMainLevel, "LevelId"),
    motor_fight_role: Table(MotorFightRole, "Id"),
    motor_fight_talent: Table(MotorFightTalent, "Id"),
    motor_fight_task: Table(MotorFightTask, "Id"),
    motor_linkage_quest: Table(MotorLinkageQuest, "TaskId"),
    motor_parkour: Table(MotorParkour, "Id"),
    motor_parkour_record: Table(MotorParkourRecord, "Id"),
    motor_parkour_reward: Table(MotorParkourReward, "Id"),
    motorcycle_challenge: Table(MotorcycleChallenge, "Id"),
    mow_tower_levels_re: Table(MowTowerLevelsRe, "Id"),
    mow_tower_reward_re: Table(MowTowerRewardRe, "Id"),
    new_player_sup_v2_trial: Table(NewPlayerSupV2Trial, "Id"),
    new_player_support_activity_v2: Table(NewPlayerSupportActivityV2, "Id"),
    new_player_support_activiy: Table(NewPlayerSupportActiviy, "Id"),
    new_player_support_task: Table(NewPlayerSupportTask, "Id"),
    new_tower_level: Table(NewTowerLevel, "Id"),
    new_tower_medal: Table(NewTowerMedal, "Id"),
    new_tower_param: Table(NewTowerParam, "ActivityId"),
    new_tower_role: Table(NewTowerRole, "Id"),
    new_tower_score_reward: Table(NewTowerScoreReward, "Id"),
    new_tower_season: Table(NewTowerSeason, "Id"),
    new_tower_season_award: Table(NewTowerSeasonAward, "Id"),
    new_tower_season_s_award: Table(NewTowerSeasonSAward, "Id"),
    new_tower_wave: Table(NewTowerWave, "Id"),
    newbie_carnival_param: Table(NewbieCarnivalParam, "ActivityId"),
    newbie_carnival_task: Table(NewbieCarnivalTask, "TaskId"),
    newbie_course: Table(NewbieCourse, "Id"),
    newbie_course_v2: Table(NewbieCourseV2, "Id"),
    newbie_main_act_reward: Table(NewbieMainActReward, "Id"),
    newbie_main_act_tab: Table(NewbieMainActTab, "Id"),
    newbie_main_act_task: Table(NewbieMainActTask, "Id"),
    online_motor_global_task: Table(OnlineMotorGlobalTask, "Id"),
    online_motor_level: Table(OnlineMotorLevel, "Id"),
    online_motor_level_task: Table(OnlineMotorLevelTask, "Id"),
    parkour_challenge: Table(ParkourChallenge, "Id"),
    person_progress_curve: Table(PersonProgressCurve, "Id"),
    phantom_battle_activity: Table(PhantomBattleActivity, "ActivityId"),
    phantom_battle_badge: Table(PhantomBattleBadge, "Id"),
    phantom_battle_badge_reward: Table(PhantomBattleBadgeReward, "Id"),
    phantom_battle_card: Table(PhantomBattleCard, "Id"),
    phantom_battle_card_reward: Table(PhantomBattleCardReward, "Id"),
    phantom_battle_card_role: Table(PhantomBattleCardRole, "Id"),
    phantom_battle_challenge: Table(PhantomBattleChallenge, "Id"),
    phantom_battle_guide: Table(PhantomBattleGuide, "Id"),
    phantom_battle_gym: Table(PhantomBattleGym, "Id"),
    phantom_battle_master_level: Table(PhantomBattleMasterLevel, "Id"),
    phantom_battle_task: Table(PhantomBattleTask, "ActivityId"),
    phantom_collect_activity: Table(PhantomCollectActivity, "Id"),
    phantom_gain: Table(PhantomGain, "Id"),
    photo_fight_activity: Table(PhotoFightActivity, "Id"),
    photo_fight_activity_group: Table(PhotoFightActivityGroup, "Id"),
    photo_fight_reward: Table(PhotoFightReward, "Id"),
    pinball_chapter_config: Table(PinballChapterConfig, "Id"),
    pinball_level_config: Table(PinballLevelConfig, "Id"),
    pinball_role_config: Table(PinballRoleConfig, "Id"),
    pinball_task: Table(PinballTask, "Id"),
    preheat_sign_re: Table(PreheatSignRe, "Id"),
    racing_bets_group_match: Table(RacingBetsGroupMatch, "Id"),
    racing_bets_leg_matches: Table(RacingBetsLegMatches, "Id"),
    racing_bets_reward: Table(RacingBetsReward, "Id"),
    racing_bets_season: Table(RacingBetsSeason, "Id"),
    realm_between_area: Table(RealmBetweenArea, "Id"),
    realm_between_challenge: Table(RealmBetweenChallenge, "Id"),
    realm_between_config: Table(RealmBetweenConfig, "ActivityId"),
    realm_between_level_exp: Table(RealmBetweenLevelExp, "Id"),
    realm_between_phantom_gain: Table(RealmBetweenPhantomGain, "Id"),
    realm_between_task: Table(RealmBetweenTask, "TaskId"),
    regress_bonus_reward: Table(RegressBonusReward, "Id"),
    regress_disposable_reward: Table(RegressDisposableReward, "Id"),
    regress_double_drop: Table(RegressDoubleDrop, "Id"),
    regress_investigation: Table(RegressInvestigation, "Id"),
    regress_quest: Table(RegressQuest, "Id"),
    regress_sign_reward: Table(RegressSignReward, "Id"),
    regress_trial_role: Table(RegressTrialRole, "Id"),
    rhythm_role: Table(RhythmRole, "Id"),
    rhythm_ship_level: Table(RhythmShipLevel, "Id"),
    rhythm_ship_planet: Table(RhythmShipPlanet, "Id"),
    rhythm_sub_level: Table(RhythmSubLevel, "Id"),
    rhythm_task: Table(RhythmTask, "Id"),
    risk_harvest_inst: Table(RiskHarvestInst, "Id"),
    risk_harvest_score_reward: Table(RiskHarvestScoreReward, "Id"),
    road_book_area: Table(RoadBookArea, "Id"),
    road_book_config: Table(RoadBookConfig, "ActivityId"),
    road_book_level_exp: Table(RoadBookLevelExp, "Id"),
    road_book_phantom_gain: Table(RoadBookPhantomGain, "Id"),
    road_book_task: Table(RoadBookTask, "TaskId"),
    rogue_res_collection: Table(RogueResCollection, "IdKey"),
    rogue_res_end_award: Table(RogueResEndAward, "Id"),
    rogue_season: Table(RogueSeason, "Id"),
    rogue_weekly_cycle: Table(RogueWeeklyCycle, "Id"),
    rogue_weekly_reward: Table(RogueWeeklyReward, "Id"),
    rogue_white_cat: Table(RogueWhiteCat, "Id"),
    rogue_white_cat_boss_reward: Table(RogueWhiteCatBossReward, "Id"),
    rogue_white_cat_inst: Table(RogueWhiteCatInst, "Id"),
    rogue_white_cat_reward: Table(RogueWhiteCatReward, "Id"),
    role_gift_config: Table(RoleGiftConfig, "Id"),
    role_skin_trial_activity: Table(RoleSkinTrialActivity, "Id"),
    role_skin_trial_info: Table(RoleSkinTrialInfo, "Id"),
    role_tower_floor: Table(RoleTowerFloor, "Id"),
    role_tower_level: Table(RoleTowerLevel, "Id"),
    role_tower_level_group: Table(RoleTowerLevelGroup, "Id"),
    role_tower_reward: Table(RoleTowerReward, "Id"),
    role_tower_score_reward: Table(RoleTowerScoreReward, "Id"),
    role_tower_stage: Table(RoleTowerStage, "Id"),
    role_tower_token: Table(RoleTowerToken, "Id"),
    role_trial_activity: Table(RoleTrialActivity, "Id"),
    role_trial_info: Table(RoleTrialInfo, "Id"),
    rover_rogue_activity: Table(RoverRogueActivity, "Id"),
    rover_rogue_bless: Table(RoverRogueBless, "Id"),
    rover_rogue_ins: Table(RoverRogueIns, "ActivityId"),
    rover_rogue_item: Table(RoverRogueItem, "Id"),
    rover_rogue_loot: Table(RoverRogueLoot, "Id"),
    rover_rogue_reward: Table(RoverRogueReward, "Id"),
    rover_rogue_role: Table(RoverRogueRole, "Id"),
    rover_rogue_talent_tree: Table(RoverRogueTalentTree, "Id"),
    score_reward: Table(ScoreReward, "Id"),
    scratch_card_activity: Table(ScratchCardActivityRe, "Id"),
    scratch_card_reward: Table(ScratchCardRewardRe, "Id"),
    scratch_card_round: Table(ScratchCardRoundRe, "RoundId"),
    scratch_card_times: Table(ScratchCardTimesRe, "TaskId"),
    skin_reward_activity_reward: Table(SkinRewardActivityReward, "Id"),
    soar_challenge: Table(SoarChallenge, "Id"),
    solar_school_task: Table(SolarSchoolTask, "Id"),
    spring_festival_area: Table(SpringFestivalArea, "Id"),
    spring_festival_reward: Table(SpringFestivalReward, "Id"),
    spring_festival_score_reward: Table(SpringFestivalScoreReward, "Id"),
    spring_festival_unlock: Table(SpringFestivalUnlock, "Id"),
    spring_reward: Table(SpringReward, "Id"),
    spring_sign: Table(SpringSign, "Id"),
    survivors_level: Table(SurvivorsLevel, "Id"),
    survivors_role: Table(SurvivorsRole, "Id"),
    survivors_score_reward: Table(SurvivorsScoreReward, "Id"),
    survivors_talent_tree: Table(SurvivorsTalentTree, "Id"),
    survivors_task: Table(SurvivorsTask, "Id"),
    survivors_weapon: Table(SurvivorsWeapon, "Id"),
    take_weeds_difficulty: Table(TakeWeedsDifficulty, "Id"),
    team_par_k_our_cfg: Table(TeamParKOurCfg, "Id"),
    team_par_k_our_reward: Table(TeamParKOurReward, "Id"),
    tetris: Table(Tetris, "Id"),
    time_point_reward_activity: Table(TimePointRewardActivity, "Id"),
    total_top_up_reward: Table(TotalTopUpReward, "Id"),
    tower_defence_instance: Table(TowerDefenceInstance, "Id"),
    tower_defence_reward: Table(TowerDefenceReward, "Id"),
    tower_guide: Table(TowerGuide, "Id"),
    track_moon_handbook_reward: Table(TrackMoonHandbookReward, "Id"),
    track_moon_phase_activity: Table(TrackMoonPhaseActivity, "Id"),
    track_moon_target: Table(TrackMoonTarget, "Id"),
    trap_defense_base_config: Table(TrapDefenseBaseConfig, "ActivityId"),
    trap_defense_item: Table(TrapDefenseItem, "Id"),
    trap_defense_item_shop: Table(TrapDefenseItemShop, "Id"),
    trap_defense_bd_group: Table(TrapDefenseBdGroup, "Id"),
    trap_defense_building_type: Table(TrapDefenseBuildingType, "Id"),
    trap_defense_auxiliary_type: Table(TrapDefenseAuxiliaryType, "Id"),
    trap_defense_activity: Table(TrapDefenseActivity, "Id"),
    trap_defense_auxiliary: Table(TrapDefenseAuxiliary, "Id"),
    trap_defense_building: Table(TrapDefenseBuilding, "Id"),
    trap_defense_reward: Table(TrapDefenseReward, "Id"),
    trap_defense_special_reward: Table(TrapDefenseSpecialReward, "Id"),
    trap_defense_tech: Table(TrapDefenseTech, "Id"),
    trap_defense_wave: Table(TrapDefenseWave, "Id"),
    travel_task: Table(TravelTask, "TaskId"),
    travel_task_area: Table(TravelTaskArea, "Id"),
    turntable_activity: Table(TurntableActivity, "Id"),
    turntable_awards: Table(TurntableAwards, "Id"),
    turntable_info: Table(TurntableInfo, "Id"),
    turntable_task: Table(TurntableTask, "TaskId"),
    weekly_frame_award: Table(WeeklyFrameAward, "Id"),
    weekly_frame_help: Table(WeeklyFrameHelp, "Id"),
    world_new_journey: Table(WorldNewJourney, "Id"),
    world_progress_curve: Table(WorldProgressCurve, "Id"),
    wuwu_task_package: Table(WuWuTaskPackage, "Id"),
    wuwu_week_task: Table(WuWuWeekTask, "Id"),
    activity_sign: Table(ActivitySign, "Id"),
    honami_story_activity: Table(HonamiStoryActivity, "ActivityId"),
    honami_story_area: Table(HonamiStoryArea, "Id"),
    honami_story_resident_task: Table(HonamiStoryResidentTask, "Id"),
    honami_story_limit_task: Table(HonamiStoryLimitTask, "Id"),
    honami_story_item_collection: Table(HonamiStoryItemCollection, "ItemId"),
    honami_story_mascot: Table(HonamiStoryMascot, "Id"),
    honami_story_score_reward: Table(HonamiStoryScoreReward, "Id"),
    honami_story_talent: Table(HonamiStoryTalent, "Id"),
    honami_story_top_tower: Table(HonamiStoryTopTower, "Id"),
    honami_story_back_pack: Table(HonamiStoryBackPack, "Id"),
    honami_story_area_task: Table(HonamiStoryAreaTask, "Id"),
    honami_story_danger_level: Table(HonamiStoryDangerLevel, "Id"),
    honami_story_life_support: Table(HonamiStoryLifeSupport, "Id"),
honami_story_item: Table(HonamiStoryItem, "Id"),
honami_story_equip: Table(HonamiStoryEquip, "Id"),
honami_story_weapon: Table(HonamiStoryWeapon, "Id"),
honami_story_weapon_suit: Table(HonamiStoryWeaponSuit, "Id"),
honami_story_weapon_slot: Table(HonamiStoryWeaponSlot, "Id"),
honami_story_role_growth: Table(HonamiStoryRoleGrowth, "Id"),
honami_story_monster_growth: Table(HonamiStoryMonsterGrowth, "Id"),
honami_story_buff_temp: Table(HonamiStoryBuffTemp, "Id"),
honami_story_buff_temp_library: Table(HonamiStoryBuffTempLibrary, "Id"),
honami_story_prop: Table(HonamiStoryProp, "Id"),
honami_story_prop_library: Table(HonamiStoryPropLibrary, "Id"),
honami_story_plugin_box_item: Table(HonamiStoryPluginBoxItem, "Id"),
honami_story_pollution: Table(HonamiStoryPollution, "Id"),
honami_story_random_level_play: Table(HonamiStoryRandomLevelPlay, "Id"),
honami_story_out_dialog: Table(HonamiStoryOutDialog, "Id"),
honami_story_plugin_slot: Table(HonamiStoryPluginSlot, "Id"),
    doll_grab_items_csv: Table(DollGrabItemsCsv, "Id"),
    doll_grab_item_combo_csv: Table(DollGrabItemComboCsv, "Id"),
    doll_grab_machine_help_info: Table(DollGrabMachineHelpInfo, "CategoryId"),
    dice_game_activity: Table(DiceGameActivity, "Id"),
    dice_game_dice: Table(DiceGameDice, "Id"),
    dice_game_badge: Table(DiceGameBadge, "Id"),
    dice_game_core_badge: Table(DiceGameCoreBadge, "Id"),
    dice_game_weather: Table(DiceGameWeather, "Id"),
    dice_game_preset: Table(DiceGamePreset, "Id"),
    dice_game_npc: Table(DiceGameNpc, "Id"),
    dice_game_dungeon_group: Table(DiceGameDungeonGroup, "Id"),
    archipelago_config: Table(ArchipelagoConfig, "ActivityId"),
    archipelago_area: Table(ArchipelagoArea, "Id"),
    archipelago_task: Table(ArchipelagoTask, "TaskId"),
    archipelago_challenge: Table(ArchipelagoChallenge, "Id"),
    archipelago_level_exp: Table(ArchipelagoLevelExp, "Id"),
    mecha_syn_activity: Table(MechaSynActivity, "ActivityId"),
    mecha_sync_levels: Table(MechaSyncLevels, "Id"),
    mecha_sync_task: Table(MechaSyncTask, "Id"),
    mecha_sync_rate: Table(MechaSyncRate, "Id"),
    mecha_score_config: Table(MechaScoreConfig, "Id"),
    mecha_score_multiplier_config: Table(MechaScoreMultiplierConfig, "TagName"),
    mecha_attr: Table(MechaAttr, "Id"),
    trial_mecha: Table(TrialMecha, "Id"),
    trial_mecha_part: Table(TrialMechaPart, "Id"),
    geograph_level: Table(GeographLevel, "Id"),
    mainline_reward_activity: Table(MainlineRewardActivity, "Id"),
    mainline_reward_activity_reward: Table(MainlineRewardActivityReward, "Id"),
    dice_game_rank: Table(DiceGameRank, "Id"),
    infr_v2_reward: Table(InfrV2Reward, "Id"),
    red_name_monster_activity: Table(RedNameMonsterActivity, "ActivityId"),
    red_name_area: Table(RedNameArea, "Id"),
    red_name_boss: Table(RedNameBoss, "Id"),
    red_name_monster: Table(RedNameMonster, "Id"),

fn loadTableItems(
    comptime T: type,
    gpa: Allocator,
    arena: *ArenaAllocator,
    io: Io,
    base_path: []const u8,
) !T {
    if (Io.Dir.readFileAlloc(Io.Dir.cwd(), io, base_path, gpa, Io.Limit.unlimited)) |content| {
        defer gpa.free(content);
        return try std.json.parseFromSliceLeaky(
            T,
            arena.allocator(),
            content,
            .{
                .ignore_unknown_fields = true,
                .allocate = .alloc_always,
                .duplicate_field_behavior = .use_last,
            },
        );
    } else |_| {}

    const base = base_path[0 .. base_path.len - ".json".len];

    const Item = std.meta.Child(T);
    var all_items: std.ArrayListUnmanaged(Item) = .empty;
    defer all_items.deinit(gpa);

    var chunk: usize = 1;
    while (true) : (chunk += 1) {
        var path_buf: [256]u8 = undefined;
        const path = std.fmt.bufPrint(
            &path_buf,
            "{s}_{d}.json",
            .{ base, chunk },
        ) catch return error.PathTooLong;

        const content = Io.Dir.readFileAlloc(Io.Dir.cwd(), io, path, gpa, Io.Limit.unlimited) catch |err| switch (err) {
            error.FileNotFound => break,
            else => return err,
        };
        defer gpa.free(content);

        const chunk_items = try std.json.parseFromSliceLeaky(
            T,
            arena.allocator(),
            content,
            .{ .ignore_unknown_fields = true, .allocate = .alloc_always },
        );
        try all_items.appendSlice(gpa, chunk_items);
    }

    if (chunk == 1) return error.FileNotFound;
    return try arena.allocator().dupe(Item, all_items.items);
}

fn loadCommonParams(gpa: Allocator, arena: *ArenaAllocator, io: Io) !CommonParam {
    const content = Io.Dir.readFileAlloc(
        Io.Dir.cwd(),
        io,
        "assets/BinData/CommonParam.json",
        gpa,
        Io.Limit.unlimited,
    ) catch |err| switch (err) {
        error.FileNotFound => return .{},
        else => return err,
    };
    defer gpa.free(content);

    return try std.json.parseFromSliceLeaky(
        CommonParam,
        arena.allocator(),
        content,
        .{ .ignore_unknown_fields = true, .allocate = .alloc_always },
    );
}

pub fn load(gpa: Allocator, io: Io) !DataTables {
    @setEvalBranchQuota(2000000);
    var tables: DataTables = undefined;

    tables.arena = ArenaAllocator.init(gpa);
    errdefer tables.arena.deinit();
    tables.common_params = try loadCommonParams(gpa, &tables.arena, io);

    inline for (std.meta.fields(DataTables)) |field| {
        if (field.type == ArenaAllocator) continue;
        if (comptime std.mem.eql(u8, field.name, "common_params")) continue;

        var table: field.type = .init;
        const base_path = "assets/BinData/" ++ field.type.json;

        const items = loadTableItems(
            @FieldType(field.type, "items"),
            gpa,
            &tables.arena,
            io,
            base_path,
        ) catch |err| {
            std.debug.print("DataTables load failed for {s} ({s}): {t}\n", .{ field.name, base_path, err });
            return err;
        };
        table.items = items;

        for (table.items, 0..) |item, index| {
            const key = @field(item, field.type.key);
            try table.index.put(tables.arena.allocator(), key, index);
        }

        @field(tables, field.name) = table;
    }

    return tables;
}

pub fn deinit(tables: *DataTables) void {
    tables.arena.deinit();
}

pub fn Table(comptime T: type, comptime key_field: [:0]const u8) type {
    @setEvalBranchQuota(500000);
    const KeyType = @FieldType(T, key_field);
    const IndexMap = switch (@typeInfo(KeyType)) {
        .int, .comptime_int => std.array_hash_map.Auto(KeyType, usize),
        .pointer => std.StringArrayHashMapUnmanaged(usize),
        else => @compileError("unsupported key type: " ++ @typeName(KeyType)),
    };

    return struct {
        pub const key = key_field;
        pub const init: @This() = .{ .items = &.{}, .index = .empty };
        pub const json = blk: {
            const t_name = @typeName(T);
            break :blk t_name[std.mem.findScalarLast(u8, t_name, '.').? + 1 ..] ++ ".json";
        };

        items: []const T,
        index: IndexMap,

        pub fn getDataById(table: @This(), id: KeyType) ?T {
            return if (table.index.get(id)) |i| table.items[i] else null;
        }
    };
}

pub fn getRolePropertyGrowth(tables: *const DataTables, level: i32, breach: i32) ?*const RolePropertyGrowth {
    for (tables.role_property_growth.items) |*config| {
        if (config.Level == level and config.BreachLevel == breach)
            return config;
    } else return null;
}

pub fn getMonsterPropertyGrowth(tables: *const DataTables, level: i32, curve_id: i32) ?*const MonsterPropertyGrowth {
    for (tables.monster_property_growth.items) |*config| {
        if (config.Level == level and config.CurveId == curve_id)
            return config;
    } else return null;
}

pub fn getProps(tables: *const DataTables, property_id: i32, gpa: Allocator) ![]i32 {
    const base_property = tables.base_property.getDataById(property_id) orelse return &.{};

    const props = try gpa.alloc(i32, @intFromEnum(pb.EAttributeType.MAX));
    @memset(props, 0);

    inline for (comptime std.meta.fields(DataTables.BaseProperty)) |field| {
        if (!@hasField(pb.EAttributeType, field.name)) continue;
        const attr_type = @field(pb.EAttributeType, field.name);

        props[@intFromEnum(attr_type)] = @field(base_property, field.name);
    }

    return props;
}

pub fn getMotorcycleConfigId(tables: *const DataTables) ?i32 {
    for (tables.explore_tools.items) |tool| {
        if (tool.SummonConfigId == 0) continue;

        const summon = tables.summon_cfg.getDataById(tool.SummonConfigId) orelse continue;
        const blueprint = blk: {
            for (tables.blueprint_config.items) |entry| {
                if (std.mem.eql(u8, entry.BlueprintType, summon.BlueprintType)) break :blk entry;
            }
            continue;
        };
        if (blueprint.EntityLogic != .Vehicle) continue;

        for (tables.template_config.items) |template| {
            if (std.mem.eql(u8, template.BlueprintType, summon.BlueprintType)) return template.Id;
        }
    }

    return null;
}

const BuffAdditionEntry = @import("../logic/events.zig").BuffAdditionEntry;

fn is_active_cond(buff: Buff) bool {
    // is_buff_active check from wicked
    return buff.ModifierMagnitude.len == 0 and
        buff.BuffAction.len == 0 and
        buff.OngoingTagRequirements.len == 0 and
        buff.OngoingTagIgnores.len == 0 and
        buff.RemovalTagRequirements.len == 0 and
        buff.RemovalTagIgnores.len == 0 and
        buff.ApplicationSourceTagIgnores.len == 0 and
        buff.ApplicationTagIgnores.len == 0 and
        buff.ExtraEffectRequirements.len == 0;
}

pub fn getRoleAutoBuffs(
    tables: *const DataTables,
    role_id: i32,
    weapon: WeaponItem,
    skill_branch: i32,
    gpa: Allocator,
) !std.ArrayListUnmanaged(BuffAdditionEntry) {
    const logger = std.log.scoped(.autobuff);
    const role_info = tables.role_info.getDataById(role_id) orelse return error.RoleNotFound;
    const weapon_conf = tables.weapon_conf.getDataById(weapon.id) orelse return error.WeaponNotFound;
    const reson_conf = tables.getWeaponReson(weapon_conf.ResonId, weapon.reson_level) orelse return error.WeaponResonNotFound;
    const additional_buffs = [_]i64{
        3003, // Remove wall run prohibition
        3004, // Remove gliding prohibition
        3127, // qte energy
        3134, // dodge energy
        1213, // Reduce stamina while flying
        1214, // Reduce stamina while flying in sprint
        1215, // Reduce stamina while flying up in sprint
        1216, // Reduce stamina while flying down in sprint
        1001000000, // Character initial buff mount
        70000077, // Role-IOU deduction control
    };
    const blacklisted_buff_id_combos = [_][]const u8{
        "666", "990", "777", "095", "402", "403", "302", "291", "98", "009", "020",
    };
    const blacklisted_tag_components = [_][]const u8{
        "Rogue",
        "肉鸽",
        "试用",
        "零能量",
        "59b4b0a5",
        "371b7a72",
        "角色.R2T1JiyanMd10011.技能标识.大招状态", // jiyan
        "23d0723c", // denia forms stuff
        "20b04084", // lynae roguelike
        "8c658780", // mornye roguelik
        "9296f07f", // amy roguelike
        "c79fde44", // qingxiao
        "fbcbee28", // qingxiao main fix
        "ed839a56", // jingran fix
        "功能.功能制作.禁止体力恢复", // qingxiao2
    };

    const maybe_init_info = tables.char_init_info.getDataById(role_id);
    var results: std.ArrayListUnmanaged(BuffAdditionEntry) = .empty;
    errdefer results.deinit(gpa);

    var do_autobuff = true;

    if (maybe_init_info) |init_info| {
        if (init_info.FightBuffs.len > 0) {
            do_autobuff = false;

            for (init_info.FightBuffs) |buff_id| {
                const buff = tables.buff.getDataById(buff_id) orelse continue;
                try results.append(gpa, .{ .id = buff_id, .is_active = is_active_cond(buff) });
            }
        }

        if (init_info.AdditionalFightBuffs) |add_role_buffs| {
            for (add_role_buffs) |buff_id| {
                const buff = tables.buff.getDataById(buff_id) orelse continue;
                try results.append(gpa, .{ .id = buff_id, .is_active = is_active_cond(buff) });
            }
        }
    }

    if (do_autobuff) {
        for (tables.buff.items) |*buff| {
            var id_buf: [20]u8 = undefined;
            var role_buf: [20]u8 = undefined;
            const id_str = std.fmt.bufPrint(&id_buf, "{d}", .{buff.Id}) catch continue;
            const role_str = std.fmt.bufPrint(&role_buf, "{d}", .{role_id}) catch continue;

            // autobuff
            if (!std.mem.startsWith(u8, id_str, role_str)) continue;
            if (id_str.len <= 4) continue;
            if (buff.DurationPolicy != .Infinite) continue;
            if (buff.ApplicationSourceTagRequirements.len != 0) continue;
            if (buff.ApplicationTagRequirements.len != 0) continue;
            if (buff.PrematureExpirationEffects.len != 0) continue;

            // roguelike buff removal
            const suffix = id_str[4..];
            const blacklisted_combo = blk: {
                for (blacklisted_buff_id_combos) |combo| {
                    if (std.mem.startsWith(u8, suffix, combo)) break :blk true;
                }
                break :blk false;
            };
            if (blacklisted_combo) continue;

            const blacklisted_tag = tag_cond: {
                for (buff.GrantedTags) |tag| {
                    for (blacklisted_tag_components) |component| {
                        if (std.mem.find(u8, tag, component) != null) break :tag_cond true;
                    }
                }
                break :tag_cond false;
            };
            if (blacklisted_tag) continue;

            if (buff.ExtraEffectID == 5) {
                const valid = buff.ExtraEffectParameters.len > 1 and calc_policy_cond: {
                    const param = buff.ExtraEffectParameters[1];
                    const hash_pos = std.mem.indexOfScalar(u8, param, '#') orelse param.len;
                    const ref_id = std.fmt.parseInt(i64, param[0..hash_pos], 10) catch break :calc_policy_cond true;
                    const ref_buff = tables.buff.getDataById(@intCast(ref_id)) orelse break :calc_policy_cond true;
                    break :calc_policy_cond ref_buff.CalculationPolicy.len > 0 and ref_buff.CalculationPolicy[0] != 0;
                };
                if (!valid) continue;
            }

            try results.append(gpa, .{ .id = buff.Id, .is_active = is_active_cond(buff.*) });
        }
    }

    if (do_autobuff) {
        var illegal_ids: std.AutoHashMapUnmanaged(i64, void) = .empty;
        defer illegal_ids.deinit(gpa);

        // resonant chain buff removal
        for (tables.resonant_chain.items) |chain| {
            if (chain.GroupId != role_id) continue;
            for (chain.BuffIds) |buff_id| {
                try illegal_ids.put(gpa, buff_id, {});
            }
        }

        // further rogue buff removal
        for (tables.rogue_res_buff.items) |rogue_char_buffs| {
            var buff_id_buf: [20]u8 = undefined;
            var role_buf: [20]u8 = undefined;
            const role_str = std.fmt.bufPrint(&role_buf, "{d}", .{role_id}) catch continue;
            const buff_id_str = std.fmt.bufPrint(&buff_id_buf, "{d}", .{rogue_char_buffs.BuffId}) catch continue;
            if (std.mem.startsWith(u8, buff_id_str, role_str)) {
                try illegal_ids.put(gpa, rogue_char_buffs.BuffId, {});
            }
            for (rogue_char_buffs.BuffIds) |buff_id| {
                var bid_buf: [20]u8 = undefined;
                const bid_str = std.fmt.bufPrint(&bid_buf, "{d}", .{buff_id}) catch continue;
                if (std.mem.startsWith(u8, bid_str, role_str)) {
                    try illegal_ids.put(gpa, buff_id, {});
                }
            }
        }

        // honami
        for (tables.honami_story_effect.items) |honami| {
            for (honami.Param) |param| {
                if (param.len < 7) continue;
                const id = std.fmt.parseInt(i64, param, 10) catch continue;
                try illegal_ids.put(gpa, id, {});
            }
        }

        // combo teaching buff removal
        for (tables.combo_teaching.items) |combo| {
            for (combo.AddBuffID) |buff_id| {
                try illegal_ids.put(gpa, buff_id, {});
            }
        }

        // le denia (handle ee id 6 (attribute event))
        for (results.items) |entry| {
            const buff = tables.buff.getDataById(@intCast(entry.id)) orelse continue;
            if (buff.ExtraEffectID != 6) continue;
            const result_param = if (buff.ExtraEffectParameters.len > 3)
                buff.ExtraEffectParameters[3]
            else
                continue;
            var it = std.mem.splitScalar(u8, result_param, '#');
            while (it.next()) |id_str| {
                const id = std.fmt.parseInt(i64, id_str, 10) catch continue;
                try illegal_ids.put(gpa, id, {});
            }
        }

        // skill branch buffs
        for (tables.skill_branch_buff.items) |branch_data| {
            if (branch_data.RoleId != role_id) continue;
            for (branch_data.Buffs) |buff_id| {
                try illegal_ids.put(gpa, buff_id, {});
            }
        }

        if (illegal_ids.count() > 0) {
            var i: usize = 0;
            while (i < results.items.len) {
                if (illegal_ids.contains(results.items[i].id)) {
                    _ = results.swapRemove(i);
                } else {
                    i += 1;
                }
            }
        }
    }

    for (additional_buffs) |id| {
        try results.append(gpa, .{ .id = id, .is_active = true });
    }

    if (tables.skill_branch_buff.getDataById(skill_branch)) |branch_data| {
        for (branch_data.Buffs) |buff_id| {
            try results.append(gpa, .{ .id = buff_id, .is_active = true });
        }
    }

    if (tables.main_role_config.getDataById(role_id)) |main_role| {
        if (mainRoleTagBuffId(main_role.Gender)) |tag_buff_id| {
            try results.append(gpa, .{ .id = tag_buff_id, .is_active = true });
        }
    }

    if (std.mem.findScalar(i32, ConcertoExceptions, role_id) == null) {
        try results.append(gpa, .{ .id = 1101002011, .is_active = true });
    }

    for (reson_conf.Effect) |id| {
        try results.append(gpa, .{ .id = id, .is_active = true });
    }

    try results.append(gpa, .{ .id = 1101007999 + role_info.ElementId, .is_active = true });
    try results.append(gpa, .{ .id = 1001001015 + (role_info.ElementId * 2), .is_active = true });
    try results.append(gpa, .{ .id = 3080 + role_info.ElementId, .is_active = true });

    logger.info("autobuff results for: {d}, {any}", .{ role_id, results.items });

    return results;
}

fn mainRoleTagBuffId(gender: i32) ?i64 {
    return switch (gender) {
        1 => 291724064,
        0 => 291724065,
        else => null,
    };
}

pub fn createBuffInformation(
    handle_id: i32,
    buff_id: i64,
    instigator_id: i64,
    entity_id: i64,
    is_active: bool,
) pb.FightBuffInformation {
    return .{
        .HandleId = handle_id,
        .BuffId = buff_id,
        .Level = 1,
        .StackCount = 1,
        .InstigatorId = instigator_id,
        .EntityId = entity_id,
        .Duration = -1.0,
        .LeftDuration = -1.0,
        .IsActive = is_active,
        .ApplyType = .Common,
        .MessageId = -1,
        .ServerId = 0,
    };
}

pub fn getWeaponReson(tables: *const DataTables, reson_id: i32, level: i32) ?*const WeaponReson {
    for (tables.weapon_reson.items) |*reson| {
        if (reson.ResonId == reson_id and reson.Level == level) return reson;
    }
    return null;
}
