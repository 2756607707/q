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
pub const Condition = @import("tables/Condition.zig");
pub const ConditionGroup = @import("tables/ConditionGroup.zig");
pub const RolePropertyGrowth = @import("tables/RolePropertyGrowth.zig");
pub const MonsterPropertyGrowth = @import("tables/MonsterPropertyGrowth.zig");
pub const InstanceDungeon = @import("tables/InstanceDungeon.zig");
pub const ExchangeReward = @import("tables/ExchangeReward.zig");
pub const ExchangeShared = @import("tables/ExchangeShared.zig");
pub const InstanceEnterControl = @import("tables/InstanceEnterControl.zig");
pub const InstanceDungeonEntrance = @import("tables/InstanceDungeonEntrance.zig");
pub const ItemInfo = @import("tables/ItemInfo.zig");
pub const Buff = @import("tables/Buff.zig");
pub const SummonCfg = @import("tables/SummonCfg.zig");
pub const ModelConfigPreload = @import("tables/ModelConfigPreload.zig");
pub const CharacterPartConfig = @import("tables/CharacterPartConfig.zig");
pub const GameplayTagParent = @import("tables/GameplayTagParent.zig");
pub const GameplayTagRemap = @import("tables/GameplayTagRemap.zig");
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
pub const RoleLevelConsume = @import("tables/RoleLevelConsume.zig");
pub const RoleExpItem = @import("tables/RoleExpItem.zig");
pub const SkillLevel = @import("tables/SkillLevel.zig");
pub const LevelEntityConfig = @import("tables/LevelEntityConfig.zig");
pub const Damage = @import("tables/Damage.zig");
pub const Area = @import("tables/Area.zig");
pub const AnimalHandBook = @import("tables/AnimalHandBook.zig");
pub const MonsterHandBook = @import("tables/MonsterHandBook.zig");
pub const PhantomHandBook = @import("tables/PhantomHandBook.zig");
pub const GeographyHandBook = @import("tables/GeographyHandBook.zig");
pub const ItemHandBook = @import("tables/ItemHandBook.zig");
pub const ChipHandBook = @import("tables/ChipHandBook.zig");
pub const NounHandBook = @import("tables/NounHandBook.zig");
pub const PhotographHandBook = @import("tables/PhotographHandBook.zig");
pub const PlotType = @import("tables/PlotType.zig");
pub const InfrV2TreeBuild = @import("tables/InfrV2TreeBuild.zig");
pub const InfrRoadBuild = @import("tables/InfrRoadBuild.zig");
pub const Teleporter = @import("tables/Teleporter.zig");
pub const Activity = @import("tables/Activity.zig");
pub const RealmBetweenConfig = @import("tables/RealmBetweenConfig.zig");
pub const RealmBetweenTask = @import("tables/RealmBetweenTask.zig");
pub const RealmBetweenArea = @import("tables/RealmBetweenArea.zig");
pub const RealmBetweenChallenge = @import("tables/RealmBetweenChallenge.zig");
pub const RealmBetweenLevelExp = @import("tables/RealmBetweenLevelExp.zig");
pub const RealmBetweenPhantomGain = @import("tables/RealmBetweenPhantomGain.zig");
pub const RoadBookConfig = @import("tables/RoadBookConfig.zig");
pub const RoadBookTask = @import("tables/RoadBookTask.zig");
pub const RoadBookArea = @import("tables/RoadBookArea.zig");
pub const RoadBookLevelExp = @import("tables/RoadBookLevelExp.zig");
pub const RoadBookPhantomGain = @import("tables/RoadBookPhantomGain.zig");
pub const MotorcycleChallenge = @import("tables/MotorcycleChallenge.zig");
pub const MapTravelConfig = @import("tables/MapTravelConfig.zig");
pub const TravelTask = @import("tables/TravelTask.zig");
pub const TravelTaskArea = @import("tables/TravelTaskArea.zig");
pub const TravelPhantomQuest = @import("tables/TravelPhantomQuest.zig");
pub const MapLevelExp = @import("tables/MapLevelExp.zig");
pub const PhantomGain = @import("tables/PhantomGain.zig");
pub const SoarChallenge = @import("tables/SoarChallenge.zig");
pub const RoleTrialActivity = @import("tables/RoleTrialActivity.zig");
pub const RoleTrialInfo = @import("tables/RoleTrialInfo.zig");
pub const RoleSkinTrialActivity = @import("tables/RoleSkinTrialActivity.zig");
pub const RoleSkinTrialInfo = @import("tables/RoleSkinTrialInfo.zig");
pub const TimeOfDay = @import("tables/TimeOfDay.zig");
pub const MoonPhaseReward = @import("tables/MoonPhaseReward.zig");
pub const PhaseOfMoon = @import("tables/PhaseOfMoon.zig");
pub const MoonLabel = @import("tables/MoonLabel.zig");
pub const WuWuTaskPackage = @import("tables/WuWuTaskPackage.zig");
pub const WuWuWeekTask = @import("tables/WuWuWeekTask.zig");
pub const DailyAdventureActivity = @import("tables/DailyAdventureActivity.zig");
pub const DailyAdventureTask = @import("tables/DailyAdventureTask.zig");
pub const DailyAdventurePoint = @import("tables/DailyAdventurePoint.zig");
pub const MatchThreeLevel = @import("tables/MatchThreeLevel.zig");
pub const ExploreActivityTask = @import("tables/ExploreActivityTask.zig");
pub const TurntableInfo = @import("tables/TurntableInfo.zig");
pub const TurntableAwards = @import("tables/TurntableAwards.zig");
pub const TurntableTask = @import("tables/TurntableTask.zig");
pub const SpringSign = @import("tables/SpringSign.zig");
pub const SpringReward = @import("tables/SpringReward.zig");
pub const SettleReward = @import("tables/SettleReward.zig");
pub const MatchThreeGameplay = @import("tables/MatchThreeGameplay.zig");
pub const MatchThreeGoal = @import("tables/MatchThreeGoal.zig");
pub const ActivitySign = @import("tables/ActivitySign.zig");
pub const Liveness = @import("tables/Liveness.zig");
pub const LivenessTask = @import("tables/LivenessTask.zig");
pub const BattlePass = @import("tables/BattlePass.zig");
pub const BattlePassTask = @import("tables/BattlePassTask.zig");
pub const BattlePassReward = @import("tables/BattlePassReward.zig");
pub const TowerSeason = @import("tables/TowerSeason.zig");
pub const TowerDifficulty = @import("tables/TowerDifficulty.zig");
pub const TowerConfig = @import("tables/TowerConfig.zig");
pub const TowerTarget = @import("tables/TowerTarget.zig");
pub const TowerSeasonReward = @import("tables/TowerSeasonReward.zig");
pub const TowerQuickPass = @import("tables/TowerQuickPass.zig");
pub const SheriffZone = @import("tables/SheriffZone.zig");
pub const SheriffAnomaly = @import("tables/SheriffAnomaly.zig");
pub const SheriffCriminal = @import("tables/SheriffCriminal.zig");
pub const SheriffClue = @import("tables/SheriffClue.zig");
pub const SheriffProgress = @import("tables/SheriffProgress.zig");
pub const SheriffEnding = @import("tables/SheriffEnding.zig");
pub const SheriffQuestionCsv = @import("tables/SheriffQuestionCsv.zig");
pub const SheriffQuestionMainCsv = @import("tables/SheriffQuestionMainCsv.zig");
pub const PayShop = @import("tables/PayShop.zig");
pub const PayShopTab = @import("tables/PayShopTab.zig");
pub const PayShopRecommend = @import("tables/PayShopRecommend.zig");
pub const PayGift = @import("tables/PayGift.zig");
pub const ForgeFormula = @import("tables/ForgeFormula.zig");
pub const ForgeSkill = @import("tables/ForgeSkill.zig");
pub const ItemExchangeContent = @import("tables/ItemExchangeContent.zig");
pub const ItemExchangeLimit = @import("tables/ItemExchangeLimit.zig");
pub const AchievementGroup = @import("tables/AchievementGroup.zig");
pub const Achievement = @import("tables/Achievement.zig");
pub const WeatherSwitch = @import("tables/WeatherSwitch.zig");
pub const Weather = @import("tables/Weather.zig");
pub const SeasonWeather = @import("tables/SeasonWeather.zig");
pub const Pay = @import("tables/Pay.zig");
pub const PayItem = @import("tables/PayItem.zig");
pub const MapFog = @import("tables/MapFog.zig");
pub const MultiMap = @import("tables/MultiMap.zig");
pub const MapBlockInfo = @import("tables/MapBlockInfo.zig");
pub const ExploreProgressReward = @import("tables/ExploreProgressReward.zig");
pub const ExploreProgress = @import("tables/ExploreProgress.zig");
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
pub const Motion = @import("tables/Motion.zig");
pub const GuideGroup = @import("tables/GuideGroup.zig");
pub const GuideTutorial = @import("tables/GuideTutorial.zig");
pub const AdventureTask = @import("tables/AdventureTask.zig");
pub const AdventureTaskChapter = @import("tables/AdventureTaskChapter.zig");
pub const MonsterDetection = @import("tables/MonsterDetection.zig");
pub const DungeonDetection = @import("tables/DungeonDetection.zig");
pub const SilentAreaDetection = @import("tables/SilentAreaDetection.zig");
pub const DetectionText = @import("tables/DetectionText.zig");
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
pub const PhantomMainProperty = @import("tables/PhantomMainProperty.zig");
pub const PhantomMainPropItem = @import("tables/PhantomMainPropItem.zig");
pub const PhantomSubProperty = @import("tables/PhantomSubProperty.zig");
pub const PhantomRarity = @import("tables/PhantomRarity.zig");
pub const PhantomQuality = @import("tables/PhantomQuality.zig");
pub const PhantomGrowth = @import("tables/PhantomGrowth.zig");
pub const PhantomLevel = @import("tables/PhantomLevel.zig");
pub const PhantomExpItem = @import("tables/PhantomExpItem.zig");
pub const PhantomVicePolishConfig = @import("tables/PhantomVicePolishConfig.zig");
pub const RefineRecommend = @import("tables/RefineRecommend.zig");
pub const PhantomDirectRefining = @import("tables/PhantomDirectRefining.zig");
pub const PhotoMemoryTopic = @import("tables/PhotoMemoryTopic.zig");
pub const PhotoMemoryCollect = @import("tables/PhotoMemoryCollect.zig");
pub const CalabashLevel = @import("tables/CalabashLevel.zig");
pub const CalabashDevelopReward = @import("tables/CalabashDevelopReward.zig");
pub const CalabashDevelopCondition = @import("tables/CalabashDevelopCondition.zig");
pub const RoleDevProsList = @import("tables/RoleDevProsList.zig");
pub const RoleDevProsProject = @import("tables/RoleDevProsProject.zig");
pub const CalabashSkin = @import("tables/CalabashSkin.zig");
pub const PhantomCollectActivity = @import("tables/PhantomCollectActivity.zig");
pub const PhantomManagePlanConfig = @import("tables/PhantomManagePlanConfig.zig");
pub const PhantomManagePlanV2 = @import("tables/PhantomManagePlanV2.zig");
pub const ShopInfo = @import("tables/ShopInfo.zig");
pub const ShopFixed = @import("tables/ShopFixed.zig");
pub const DropPackage = @import("tables/DropPackage.zig");
pub const PropValue = @import("tables/PropValue.zig");
pub const PlayerExp = @import("tables/PlayerExp.zig");
pub const WorldLevel = @import("tables/WorldLevel.zig");
pub const AchievementStarLevel = @import("tables/AchievementStarLevel.zig");
pub const WeeklyFrameAward = @import("tables/WeeklyFrameAward.zig");
pub const WeeklyFrameHelp = @import("tables/WeeklyFrameHelp.zig");
pub const RogueWeeklyCycle = @import("tables/RogueWeeklyCycle.zig");
pub const RogueSeason = @import("tables/RogueSeason.zig");
pub const RogueWeeklyReward = @import("tables/RogueWeeklyReward.zig");
pub const WeekCard = @import("tables/WeekCard.zig");
pub const WeekCardContent = @import("tables/WeekCardContent.zig");
pub const MonthCardContent = @import("tables/MonthCardContent.zig");
pub const ScratchCardActivityRe = @import("tables/ScratchCardActivityRe.zig");
pub const ScratchCardRoundRe = @import("tables/ScratchCardRoundRe.zig");
pub const ScratchCardTimesRe = @import("tables/ScratchCardTimesRe.zig");
pub const ScratchCardRewardRe = @import("tables/ScratchCardRewardRe.zig");
pub const TimePointRewardActivity = @import("tables/TimePointRewardActivity.zig");
pub const AdvertisingPageInfo = @import("tables/AdvertisingPageInfo.zig");
pub const RoleGiftConfig = @import("tables/RoleGiftConfig.zig");
pub const TrackMoonPhaseActivity = @import("tables/TrackMoonPhaseActivity.zig");
pub const LinkageReward = @import("tables/LinkageReward.zig");
pub const NewbieCourse = @import("tables/NewbieCourse.zig");
pub const NewbieCourseV2 = @import("tables/NewbieCourseV2.zig");
pub const NewbieMainActTab = @import("tables/NewbieMainActTab.zig");
pub const NewbieMainActTask = @import("tables/NewbieMainActTask.zig");
pub const NewbieMainActReward = @import("tables/NewbieMainActReward.zig");
pub const RewardConfig = @import("tables/RewardConfig.zig");
pub const LevelPlayData = @import("tables/LevelPlayData.zig");
pub const LevelPlayInfoMappingConfig = @import("tables/LevelPlayInfoMappingConfig.zig");
pub const PhotoFightActivity = @import("tables/PhotoFightActivity.zig");
pub const PhotoFightActivityGroup = @import("tables/PhotoFightActivityGroup.zig");
pub const PhotoFightReward = @import("tables/PhotoFightReward.zig");
pub const BabelTowerActivity = @import("tables/BabelTowerActivity.zig");
pub const BabelTowerLevel = @import("tables/BabelTowerLevel.zig");
pub const BabelTowerDeTerm = @import("tables/BabelTowerDeTerm.zig");
pub const BabelTowerDeTermMutex = @import("tables/BabelTowerDeTermMutex.zig");
pub const BabelTowerBuff = @import("tables/BabelTowerBuff.zig");
pub const BabelTowerTask = @import("tables/BabelTowerTask.zig");
pub const BabelTowerDailyTask = @import("tables/BabelTowerDailyTask.zig");
pub const BabelTowerDifficulty = @import("tables/BabelTowerDifficulty.zig");
pub const BabelTowerQuick = @import("tables/BabelTowerQuick.zig");
pub const SlashAndTowerCfg = @import("tables/SlashAndTowerCfg.zig");
pub const SlashAndTowerReward = @import("tables/SlashAndTowerReward.zig");
pub const SlashAndTowerSeason = @import("tables/SlashAndTowerSeason.zig");
pub const MonsterInfo = @import("tables/MonsterInfo.zig");
pub const SlashTowerStageInfo = @import("tables/SlashTowerStageInfo.zig");
pub const QuestBranchConfig = @import("tables/QuestBranchConfig.zig");
pub const QuestBranchPageConfig = @import("tables/QuestBranchPageConfig.zig");
pub const QuestBranchComponentGroup = @import("tables/QuestBranchComponentGroup.zig");
pub const QuestTimePointConfig = @import("tables/QuestTimePointConfig.zig");
pub const QuestTreeChapter = @import("tables/QuestTreeChapter.zig");
pub const QuestTreeNode = @import("tables/QuestTreeNode.zig");
pub const QuestTreeNodeUnlock = @import("tables/QuestTreeNodeUnlock.zig");
pub const QuestReviewEntry = @import("tables/QuestReviewEntry.zig");
pub const QuestReviewTab = @import("tables/QuestReviewTab.zig");
pub const QuestReviewTree = @import("tables/QuestReviewTree.zig");
pub const QuestReviewLine = @import("tables/QuestReviewLine.zig");
pub const QuestReviewNode = @import("tables/QuestReviewNode.zig");
pub const QuestData = @import("tables/QuestData.zig");

pub const ActivityLinkage = @import("tables/ActivityLinkage.zig");
pub const SkinRewardActivityReward = @import("tables/SkinRewardActivityReward.zig");
pub const PreheatSignRe = @import("tables/PreheatSignRe.zig");
pub const FeiXuePreheat = @import("tables/FeiXuePreheat.zig");
pub const WorldNewJourney = @import("tables/WorldNewJourney.zig");
pub const AdventureTaskChapterV2 = @import("tables/AdventureTaskChapterV2.zig");
pub const AdventureTaskV2 = @import("tables/AdventureTaskV2.zig");
pub const AdventureRole = @import("tables/AdventureRole.zig");
pub const NewbieCarnivalParam = @import("tables/NewbieCarnivalParam.zig");
pub const NewbieCarnivalRole = @import("tables/NewbieCarnivalRole.zig");
pub const NewbieCarnivalTaskType = @import("tables/NewbieCarnivalTaskType.zig");
pub const NewbieCarnivalTask = @import("tables/NewbieCarnivalTask.zig");
pub const NewPlayerSupportActiviy = @import("tables/NewPlayerSupportActiviy.zig");
pub const NewPlayerSupportTask = @import("tables/NewPlayerSupportTask.zig");
pub const TrialRoleInfo = @import("tables/TrialRoleInfo.zig");
pub const NewPlayerSupportActivityV2 = @import("tables/NewPlayerSupportActivityV2.zig");
pub const NewPlayerSupV2Trial = @import("tables/NewPlayerSupV2Trial.zig");
pub const CoopRole = @import("tables/CoopRole.zig");
pub const CoopRoleLevel = @import("tables/CoopRoleLevel.zig");
pub const CoopSpReward = @import("tables/CoopSpReward.zig");
pub const CoopTaskConfig = @import("tables/CoopTaskConfig.zig");
pub const GatherActivity = @import("tables/GatherActivity.zig");
pub const ParkourChallenge = @import("tables/ParkourChallenge.zig");
pub const LifePointActivity = @import("tables/LifePointActivity.zig");
pub const LifePointEntrance = @import("tables/LifePointEntrance.zig");
pub const LifePointGroup = @import("tables/LifePointGroup.zig");
pub const LifePointChallenge = @import("tables/LifePointChallenge.zig");
pub const FunPlayActivityChallenge = @import("tables/FunPlayActivityChallenge.zig");
pub const FunPlaySharpComment = @import("tables/FunPlaySharpComment.zig");
pub const TeamParKOurCfg = @import("tables/TeamParKOurCfg.zig");
pub const TeamParKOurReward = @import("tables/TeamParKOurReward.zig");
pub const KujiActivity = @import("tables/KujiActivity.zig");
pub const KujiAwardsGroup = @import("tables/KujiAwardsGroup.zig");
pub const KujiQuest = @import("tables/KujiQuest.zig");
pub const GuQinActivityParam = @import("tables/GuQinActivityParam.zig");
pub const GuQinActivityTask = @import("tables/GuQinActivityTask.zig");
pub const DoubleRewardActivity = @import("tables/DoubleRewardActivity.zig");
pub const ActivityQuestConfig = @import("tables/ActivityQuestConfig.zig");
pub const AbyssActivity = @import("tables/AbyssActivity.zig");
pub const AbyssCastDesc = @import("tables/AbyssCastDesc.zig");
pub const AbyssInst = @import("tables/AbyssInst.zig");
pub const AbyssItem = @import("tables/AbyssItem.zig");
pub const AbyssLittleRole = @import("tables/AbyssLittleRole.zig");
pub const AbyssPluginPropDesc = @import("tables/AbyssPluginPropDesc.zig");
pub const AbyssQuality = @import("tables/AbyssQuality.zig");
pub const AbyssReward = @import("tables/AbyssReward.zig");
pub const AbyssRewardTab = @import("tables/AbyssRewardTab.zig");
pub const AbyssRewardType = @import("tables/AbyssRewardType.zig");
pub const AbyssRoleLevel = @import("tables/AbyssRoleLevel.zig");
pub const AbyssRoleSlot = @import("tables/AbyssRoleSlot.zig");
pub const AbyssRoom = @import("tables/AbyssRoom.zig");
pub const AbyssRoute = @import("tables/AbyssRoute.zig");
pub const AbyssSettle = @import("tables/AbyssSettle.zig");
pub const AbyssSynthesis = @import("tables/AbyssSynthesis.zig");
pub const AnniversaryEntrance = @import("tables/AnniversaryEntrance.zig");
pub const AvignonStage = @import("tables/AvignonStage.zig");
pub const AvignonTask = @import("tables/AvignonTask.zig");
pub const BlackCoastThemeConfig = @import("tables/BlackCoastThemeConfig.zig");
pub const BlackCoastThemeRewardRe = @import("tables/BlackCoastThemeRewardRe.zig");
pub const BlackCoastThemeStageRe = @import("tables/BlackCoastThemeStageRe.zig");
pub const BlackCoastThemeTaskRe = @import("tables/BlackCoastThemeTaskRe.zig");
pub const BossPilingBuff = @import("tables/BossPilingBuff.zig");
pub const BossPilingLevels = @import("tables/BossPilingLevels.zig");
pub const BossPilingTask = @import("tables/BossPilingTask.zig");
pub const BossRushActivity = @import("tables/BossRushActivity.zig");
pub const BossRushBuff = @import("tables/BossRushBuff.zig");
pub const BossRushBuffDesc = @import("tables/BossRushBuffDesc.zig");
pub const BossRushMapMark = @import("tables/BossRushMapMark.zig");
pub const BossRushScore = @import("tables/BossRushScore.zig");
pub const BossRushTaskConfig = @import("tables/BossRushTaskConfig.zig");
pub const BossRushTaskTab = @import("tables/BossRushTaskTab.zig");
pub const BossRushTimer = @import("tables/BossRushTimer.zig");
pub const BranchLine = @import("tables/BranchLine.zig");
pub const Brochure = @import("tables/Brochure.zig");
pub const BuffGroup = @import("tables/BuffGroup.zig");
pub const Building = @import("tables/Building.zig");
pub const BuildingUpGradeCurve = @import("tables/BuildingUpGradeCurve.zig");
pub const Character = @import("tables/Character.zig");
pub const ConsumptiveActivity = @import("tables/ConsumptiveActivity.zig");
pub const ConsumptiveTask = @import("tables/ConsumptiveTask.zig");
pub const ConsumptiveTaskTab = @import("tables/ConsumptiveTaskTab.zig");
pub const CorniceChallenge = @import("tables/CorniceChallenge.zig");
pub const CorniceQuest = @import("tables/CorniceQuest.zig");
pub const DaemonHackConfigCsv = @import("tables/DaemonHackConfigCsv.zig");
pub const Dango = @import("tables/Dango.zig");
pub const DangoBrawlActivity = @import("tables/DangoBrawlActivity.zig");
pub const DangoBrawlBuff = @import("tables/DangoBrawlBuff.zig");
pub const DangoBrawlChallenge = @import("tables/DangoBrawlChallenge.zig");
pub const DangoBrawlDamageShow = @import("tables/DangoBrawlDamageShow.zig");
pub const DangoBrawlEffect = @import("tables/DangoBrawlEffect.zig");
pub const DangoBrawlItem = @import("tables/DangoBrawlItem.zig");
pub const DangoBrawlItemCompose = @import("tables/DangoBrawlItemCompose.zig");
pub const DangoBrawlItemQuality = @import("tables/DangoBrawlItemQuality.zig");
pub const DangoBrawlItemSubType = @import("tables/DangoBrawlItemSubType.zig");
pub const DangoBrawlItemType = @import("tables/DangoBrawlItemType.zig");
pub const DangoBrawlLevel = @import("tables/DangoBrawlLevel.zig");
pub const DangoBrawlObjectTemplate = @import("tables/DangoBrawlObjectTemplate.zig");
pub const DangoBrawlOccupation = @import("tables/DangoBrawlOccupation.zig");
pub const DangoBrawlOccupationTag = @import("tables/DangoBrawlOccupationTag.zig");
pub const DangoBrawlOpponent = @import("tables/DangoBrawlOpponent.zig");
pub const DangoBrawlPassiveSkill = @import("tables/DangoBrawlPassiveSkill.zig");
pub const DangoBrawlProGroup = @import("tables/DangoBrawlProGroup.zig");
pub const DangoBrawlReward = @import("tables/DangoBrawlReward.zig");
pub const DangoBrawlRewardTab = @import("tables/DangoBrawlRewardTab.zig");
pub const DangoBrawlRole = @import("tables/DangoBrawlRole.zig");
pub const DangoBrawlRound = @import("tables/DangoBrawlRound.zig");
pub const DangoBrawlScoreReward = @import("tables/DangoBrawlScoreReward.zig");
pub const DangoBrawlShopEvt = @import("tables/DangoBrawlShopEvt.zig");
pub const DangoBrawlShopRefresh = @import("tables/DangoBrawlShopRefresh.zig");
pub const DangoBrawlSkill = @import("tables/DangoBrawlSkill.zig");
pub const DangoBroadcast = @import("tables/DangoBroadcast.zig");
pub const DangoMonopoly = @import("tables/DangoMonopoly.zig");
pub const DangoMonopolyBoard = @import("tables/DangoMonopolyBoard.zig");
pub const DangoMonopolyDice = @import("tables/DangoMonopolyDice.zig");
pub const DangoMonopolyGrid = @import("tables/DangoMonopolyGrid.zig");
pub const DangoMonopolyMapPoint = @import("tables/DangoMonopolyMapPoint.zig");
pub const DangoMonopolyProperty = @import("tables/DangoMonopolyProperty.zig");
pub const DangoMonopolyPropertyType = @import("tables/DangoMonopolyPropertyType.zig");
pub const DangoMonopolyTask = @import("tables/DangoMonopolyTask.zig");
pub const DangoSkill = @import("tables/DangoSkill.zig");
pub const DangoSkillEffect = @import("tables/DangoSkillEffect.zig");
pub const DangoTrashTalk = @import("tables/DangoTrashTalk.zig");
pub const DirectTrainActivity = @import("tables/DirectTrainActivity.zig");
pub const DirectTrainHighlight = @import("tables/DirectTrainHighlight.zig");
pub const DirectTrainMain = @import("tables/DirectTrainMain.zig");
pub const DirectTrainPro = @import("tables/DirectTrainPro.zig");
pub const DrinksBatching = @import("tables/DrinksBatching.zig");
pub const DrinksDialog = @import("tables/DrinksDialog.zig");
pub const DrinksDrinkBase = @import("tables/DrinksDrinkBase.zig");
pub const DrinksDrinkMix = @import("tables/DrinksDrinkMix.zig");
pub const DrinksFlavorRange = @import("tables/DrinksFlavorRange.zig");
pub const DrinksFlavorType = @import("tables/DrinksFlavorType.zig");
pub const DrinksOrnament = @import("tables/DrinksOrnament.zig");
pub const DrinksParam = @import("tables/DrinksParam.zig");
pub const DrinksRequireList = @import("tables/DrinksRequireList.zig");
pub const DrinksRoleInvite = @import("tables/DrinksRoleInvite.zig");
pub const DrinksRoleLikeDrink = @import("tables/DrinksRoleLikeDrink.zig");
pub const DrinksStepConfig = @import("tables/DrinksStepConfig.zig");
pub const DropCatchDropItem = @import("tables/DropCatchDropItem.zig");
pub const DropCatchDropPool = @import("tables/DropCatchDropPool.zig");
pub const DropCatchGameplay = @import("tables/DropCatchGameplay.zig");
pub const DropCatchReward = @import("tables/DropCatchReward.zig");
pub const DropCatchRole = @import("tables/DropCatchRole.zig");
pub const DropCatchRoleBook = @import("tables/DropCatchRoleBook.zig");
pub const EdgeRunner = @import("tables/EdgeRunner.zig");
pub const EdgeRunnerLordGym = @import("tables/EdgeRunnerLordGym.zig");
pub const EdgeRunnerReward = @import("tables/EdgeRunnerReward.zig");
pub const EdgeRunnerScoreReward = @import("tables/EdgeRunnerScoreReward.zig");
pub const EdgeRunnerTag = @import("tables/EdgeRunnerTag.zig");
pub const EdgeRunnerTrial = @import("tables/EdgeRunnerTrial.zig");
pub const LordGym = @import("tables/LordGym.zig");
pub const LordGymEntrance = @import("tables/LordGymEntrance.zig");
pub const EdgeRunnerUnlock = @import("tables/EdgeRunnerUnlock.zig");
pub const EncircleChallenge = @import("tables/EncircleChallenge.zig");
pub const EncircleChallengeGroup = @import("tables/EncircleChallengeGroup.zig");
pub const EncircleMap = @import("tables/EncircleMap.zig");
pub const EncircleMapItem = @import("tables/EncircleMapItem.zig");
pub const EntrustFinishDialog = @import("tables/EntrustFinishDialog.zig");
pub const EntrustRole = @import("tables/EntrustRole.zig");
pub const EntrustRoleLevel = @import("tables/EntrustRoleLevel.zig");
pub const EntrustType = @import("tables/EntrustType.zig");
pub const ErrorCode = @import("tables/ErrorCode.zig");
pub const Evaluate = @import("tables/Evaluate.zig");
pub const FarmGoldActivity = @import("tables/FarmGoldActivity.zig");
pub const FarmGoldDifficulty = @import("tables/FarmGoldDifficulty.zig");
pub const FarmGoldMapMark = @import("tables/FarmGoldMapMark.zig");
pub const FarmGoldRecommendTag = @import("tables/FarmGoldRecommendTag.zig");
pub const FarmGoldScore = @import("tables/FarmGoldScore.zig");
pub const FishingActivity = @import("tables/FishingActivity.zig");
pub const FishingActivityGroup = @import("tables/FishingActivityGroup.zig");
pub const FishingActivityLimitTask = @import("tables/FishingActivityLimitTask.zig");
pub const FishingActivityMilestone = @import("tables/FishingActivityMilestone.zig");
pub const FishingCage = @import("tables/FishingCage.zig");
pub const FishingDelivery = @import("tables/FishingDelivery.zig");
pub const FishingEntrust = @import("tables/FishingEntrust.zig");
pub const FishingEntrustPool = @import("tables/FishingEntrustPool.zig");
pub const FishingEntrustType = @import("tables/FishingEntrustType.zig");
pub const FishingGridItemShape = @import("tables/FishingGridItemShape.zig");
pub const FishingIllustratedReward = @import("tables/FishingIllustratedReward.zig");
pub const FishingItem = @import("tables/FishingItem.zig");
pub const FishingManualRefresh = @import("tables/FishingManualRefresh.zig");
pub const FishingNotice = @import("tables/FishingNotice.zig");
pub const FishingNpcPerform = @import("tables/FishingNpcPerform.zig");
pub const FishingPoint = @import("tables/FishingPoint.zig");
pub const FishingPort = @import("tables/FishingPort.zig");
pub const FishingPosition = @import("tables/FishingPosition.zig");
pub const FishingQteConfig = @import("tables/FishingQteConfig.zig");
pub const FishingQuality = @import("tables/FishingQuality.zig");
pub const FishingReputation = @import("tables/FishingReputation.zig");
pub const FishingShipSkin = @import("tables/FishingShipSkin.zig");
pub const FishingTag = @import("tables/FishingTag.zig");
pub const FishingTech = @import("tables/FishingTech.zig");
pub const FishingTechEffect = @import("tables/FishingTechEffect.zig");
pub const FloroRanchAction = @import("tables/FloroRanchAction.zig");
pub const FloroRanchActionType = @import("tables/FloroRanchActionType.zig");
pub const FloroRanchActivity = @import("tables/FloroRanchActivity.zig");
pub const FloroRanchAudio = @import("tables/FloroRanchAudio.zig");
pub const FloroRanchBuff = @import("tables/FloroRanchBuff.zig");
pub const FloroRanchBuffType = @import("tables/FloroRanchBuffType.zig");
pub const FloroRanchCard = @import("tables/FloroRanchCard.zig");
pub const FloroRanchCardGroup = @import("tables/FloroRanchCardGroup.zig");
pub const FloroRanchCardWeight = @import("tables/FloroRanchCardWeight.zig");
pub const FloroRanchChoiceType = @import("tables/FloroRanchChoiceType.zig");
pub const FloroRanchCurrency = @import("tables/FloroRanchCurrency.zig");
pub const FloroRanchEvent = @import("tables/FloroRanchEvent.zig");
pub const FloroRanchEventGroup = @import("tables/FloroRanchEventGroup.zig");
pub const FloroRanchFilterType = @import("tables/FloroRanchFilterType.zig");
pub const FloroRanchIns = @import("tables/FloroRanchIns.zig");
pub const FloroRanchRace = @import("tables/FloroRanchRace.zig");
pub const FloroRanchRarity = @import("tables/FloroRanchRarity.zig");
pub const FloroRanchRefresh = @import("tables/FloroRanchRefresh.zig");
pub const FloroRanchReward = @import("tables/FloroRanchReward.zig");
pub const FloroRanchSkill = @import("tables/FloroRanchSkill.zig");
pub const FloroRanchSkillType = @import("tables/FloroRanchSkillType.zig");
pub const FloroRanchSubChoice = @import("tables/FloroRanchSubChoice.zig");
pub const FloroRanchSubIns = @import("tables/FloroRanchSubIns.zig");
pub const FloroRanchTag = @import("tables/FloroRanchTag.zig");
pub const FloroRanchTask = @import("tables/FloroRanchTask.zig");
pub const FloroRanchTaskTab = @import("tables/FloroRanchTaskTab.zig");
pub const FloroRanchTech = @import("tables/FloroRanchTech.zig");
pub const FloroRanchTechEffect = @import("tables/FloroRanchTechEffect.zig");
pub const FloroRanchTerrain = @import("tables/FloroRanchTerrain.zig");
pub const FloroRanchToy = @import("tables/FloroRanchToy.zig");
pub const FloroRanchToyWeight = @import("tables/FloroRanchToyWeight.zig");
pub const FloroRanchUnitType = @import("tables/FloroRanchUnitType.zig");
pub const FloroRanchWeeklEventGroup = @import("tables/FloroRanchWeeklEventGroup.zig");
pub const FloroRanchWeeklyChoice = @import("tables/FloroRanchWeeklyChoice.zig");
pub const FloroRanchWeeklyEvent = @import("tables/FloroRanchWeeklyEvent.zig");
pub const Furniture = @import("tables/Furniture.zig");
pub const FurnitureDiyTag = @import("tables/FurnitureDiyTag.zig");
pub const FurnitureFilterConfig = @import("tables/FurnitureFilterConfig.zig");
pub const FurniturePresetConfig = @import("tables/FurniturePresetConfig.zig");
pub const FurnitureQualityConfig = @import("tables/FurnitureQualityConfig.zig");
pub const GiantAnimationRegister = @import("tables/GiantAnimationRegister.zig");
pub const GiantDeliveryReward = @import("tables/GiantDeliveryReward.zig");
pub const GiantItem = @import("tables/GiantItem.zig");
pub const GiantItemAccess = @import("tables/GiantItemAccess.zig");
pub const GiantLevelUnlock = @import("tables/GiantLevelUnlock.zig");
pub const GiantResponse = @import("tables/GiantResponse.zig");
pub const GiantTotalProgress = @import("tables/GiantTotalProgress.zig");
pub const GolemCrack = @import("tables/GolemCrack.zig");
pub const GuessJokerAIPlotConfig = @import("tables/GuessJokerAIPlotConfig.zig");
pub const GuessJokerAiConfig = @import("tables/GuessJokerAiConfig.zig");
pub const GuessJokerLevel = @import("tables/GuessJokerLevel.zig");
pub const GuessJokerParam = @import("tables/GuessJokerParam.zig");
pub const GuessJokerPlotConfig = @import("tables/GuessJokerPlotConfig.zig");
pub const JokerDeck = @import("tables/JokerDeck.zig");
pub const JokerSkill = @import("tables/JokerSkill.zig");
pub const JokerSkillTriggle = @import("tables/JokerSkillTriggle.zig");
pub const KillMonstersScores = @import("tables/KillMonstersScores.zig");
pub const KurotatoActivityConfig = @import("tables/KurotatoActivityConfig.zig");
pub const KurotatoBuild = @import("tables/KurotatoBuild.zig");
pub const KurotatoCharacter = @import("tables/KurotatoCharacter.zig");
pub const KurotatoCharacterUpgrade = @import("tables/KurotatoCharacterUpgrade.zig");
pub const KurotatoDeathrattle = @import("tables/KurotatoDeathrattle.zig");
pub const KurotatoDraw = @import("tables/KurotatoDraw.zig");
pub const KurotatoDrop = @import("tables/KurotatoDrop.zig");
pub const KurotatoEffect = @import("tables/KurotatoEffect.zig");
pub const KurotatoExp = @import("tables/KurotatoExp.zig");
pub const KurotatoFormula = @import("tables/KurotatoFormula.zig");
pub const KurotatoGeneralGrowth = @import("tables/KurotatoGeneralGrowth.zig");
pub const KurotatoHandbook = @import("tables/KurotatoHandbook.zig");
pub const KurotatoItem = @import("tables/KurotatoItem.zig");
pub const KurotatoLevel = @import("tables/KurotatoLevel.zig");
pub const KurotatoLevelCharacter = @import("tables/KurotatoLevelCharacter.zig");
pub const KurotatoLevelGroup = @import("tables/KurotatoLevelGroup.zig");
pub const KurotatoLevelGrowth = @import("tables/KurotatoLevelGrowth.zig");
pub const KurotatoLevelSecondGroup = @import("tables/KurotatoLevelSecondGroup.zig");
pub const KurotatoLimitAward = @import("tables/KurotatoLimitAward.zig");
pub const KurotatoMonster = @import("tables/KurotatoMonster.zig");
pub const KurotatoMonsterAttribute = @import("tables/KurotatoMonsterAttribute.zig");
pub const KurotatoMonsterBody = @import("tables/KurotatoMonsterBody.zig");
pub const KurotatoMonsterRisk = @import("tables/KurotatoMonsterRisk.zig");
pub const KurotatoMonsterTag = @import("tables/KurotatoMonsterTag.zig");
pub const KurotatoMonsterType = @import("tables/KurotatoMonsterType.zig");
pub const KurotatoProperty = @import("tables/KurotatoProperty.zig");
pub const KurotatoQuality = @import("tables/KurotatoQuality.zig");
pub const KurotatoResAward = @import("tables/KurotatoResAward.zig");
pub const KurotatoRewardTab = @import("tables/KurotatoRewardTab.zig");
pub const KurotatoScoreAward = @import("tables/KurotatoScoreAward.zig");
pub const KurotatoSpawn = @import("tables/KurotatoSpawn.zig");
pub const KurotatoStructure = @import("tables/KurotatoStructure.zig");
pub const KurotatoTag = @import("tables/KurotatoTag.zig");
pub const KurotatoWave = @import("tables/KurotatoWave.zig");
pub const KurotatoWaveLevel = @import("tables/KurotatoWaveLevel.zig");
pub const KurotatoWaypoints = @import("tables/KurotatoWaypoints.zig");
pub const KurotatoWeapon = @import("tables/KurotatoWeapon.zig");
pub const KurotatoWeaponBuild = @import("tables/KurotatoWeaponBuild.zig");
pub const KurotatoWeaponGroup = @import("tables/KurotatoWeaponGroup.zig");
pub const LineCrossActivity = @import("tables/LineCrossActivity.zig");
pub const LineCrossChallenge = @import("tables/LineCrossChallenge.zig");
pub const LineCrossEntrance = @import("tables/LineCrossEntrance.zig");
pub const LineCrossGroup = @import("tables/LineCrossGroup.zig");
pub const LongShanActivityConfig = @import("tables/LongShanActivityConfig.zig");
pub const LongShanScoreReward = @import("tables/LongShanScoreReward.zig");
pub const LongShanStage = @import("tables/LongShanStage.zig");
pub const LongShanTask = @import("tables/LongShanTask.zig");
pub const LongShanUiConfig = @import("tables/LongShanUiConfig.zig");
pub const MainLine = @import("tables/MainLine.zig");
pub const MotorDecalPreview = @import("tables/MotorDecalPreview.zig");
pub const MotorDecalQuest = @import("tables/MotorDecalQuest.zig");
pub const MotorDevelopActivity = @import("tables/MotorDevelopActivity.zig");
pub const MotorDevelopTask = @import("tables/MotorDevelopTask.zig");
pub const MotorFightActivity = @import("tables/MotorFightActivity.zig");
pub const MotorFightAttr = @import("tables/MotorFightAttr.zig");
pub const MotorFightAttrShow = @import("tables/MotorFightAttrShow.zig");
pub const MotorFightBossDrop = @import("tables/MotorFightBossDrop.zig");
pub const MotorFightBossRefresh = @import("tables/MotorFightBossRefresh.zig");
pub const MotorFightBuffEffect = @import("tables/MotorFightBuffEffect.zig");
pub const MotorFightBuffGate = @import("tables/MotorFightBuffGate.zig");
pub const MotorFightBuffGateRefresh = @import("tables/MotorFightBuffGateRefresh.zig");
pub const MotorFightCollection = @import("tables/MotorFightCollection.zig");
pub const MotorFightCondition = @import("tables/MotorFightCondition.zig");
pub const MotorFightItem = @import("tables/MotorFightItem.zig");
pub const MotorFightItemType = @import("tables/MotorFightItemType.zig");
pub const MotorFightLevel = @import("tables/MotorFightLevel.zig");
pub const MotorFightLevelType = @import("tables/MotorFightLevelType.zig");
pub const MotorFightMainLevel = @import("tables/MotorFightMainLevel.zig");
pub const MotorFightMonsterDrop = @import("tables/MotorFightMonsterDrop.zig");
pub const MotorFightMonsterRefresh = @import("tables/MotorFightMonsterRefresh.zig");
pub const MotorFightQuality = @import("tables/MotorFightQuality.zig");
pub const MotorFightRank = @import("tables/MotorFightRank.zig");
pub const MotorFightRole = @import("tables/MotorFightRole.zig");
pub const MotorFightSubLevel = @import("tables/MotorFightSubLevel.zig");
pub const MotorFightTalent = @import("tables/MotorFightTalent.zig");
pub const MotorFightTask = @import("tables/MotorFightTask.zig");
pub const MotorFightTaskTab = @import("tables/MotorFightTaskTab.zig");
pub const MotorFightWave = @import("tables/MotorFightWave.zig");
pub const MotorFightWaveGroup = @import("tables/MotorFightWaveGroup.zig");
pub const MotorLinkageQuest = @import("tables/MotorLinkageQuest.zig");
pub const MotorOnlineBuff = @import("tables/MotorOnlineBuff.zig");
pub const MotorOnlineRoleSkin = @import("tables/MotorOnlineRoleSkin.zig");
pub const MotorParkour = @import("tables/MotorParkour.zig");
pub const MotorParkourNPC = @import("tables/MotorParkourNPC.zig");
pub const MotorParkourRank = @import("tables/MotorParkourRank.zig");
pub const MotorParkourRecord = @import("tables/MotorParkourRecord.zig");
pub const MotorParkourReward = @import("tables/MotorParkourReward.zig");
pub const MowTowerBuffRe = @import("tables/MowTowerBuffRe.zig");
pub const MowTowerLevelsRe = @import("tables/MowTowerLevelsRe.zig");
pub const MowTowerRewardRe = @import("tables/MowTowerRewardRe.zig");
pub const NewTowerBossBuff = @import("tables/NewTowerBossBuff.zig");
pub const NewTowerBuff = @import("tables/NewTowerBuff.zig");
pub const NewTowerLevel = @import("tables/NewTowerLevel.zig");
pub const NewTowerMedal = @import("tables/NewTowerMedal.zig");
pub const NewTowerParam = @import("tables/NewTowerParam.zig");
pub const NewTowerRole = @import("tables/NewTowerRole.zig");
pub const NewTowerScoreLevel = @import("tables/NewTowerScoreLevel.zig");
pub const NewTowerScoreReward = @import("tables/NewTowerScoreReward.zig");
pub const NewTowerSeason = @import("tables/NewTowerSeason.zig");
pub const NewTowerSeasonAward = @import("tables/NewTowerSeasonAward.zig");
pub const NewTowerSeasonSAward = @import("tables/NewTowerSeasonSAward.zig");
pub const NewTowerTag = @import("tables/NewTowerTag.zig");
pub const NewTowerTeamFeature = @import("tables/NewTowerTeamFeature.zig");
pub const NewTowerWave = @import("tables/NewTowerWave.zig");
pub const OnlineMotorBroadcast = @import("tables/OnlineMotorBroadcast.zig");
pub const OnlineMotorGlobalTask = @import("tables/OnlineMotorGlobalTask.zig");
pub const OnlineMotorLevel = @import("tables/OnlineMotorLevel.zig");
pub const OnlineMotorLevelTask = @import("tables/OnlineMotorLevelTask.zig");
pub const PersonProgressCurve = @import("tables/PersonProgressCurve.zig");
pub const PhantomBattleActivity = @import("tables/PhantomBattleActivity.zig");
pub const PhantomBattleBadge = @import("tables/PhantomBattleBadge.zig");
pub const PhantomBattleBadgeGroup = @import("tables/PhantomBattleBadgeGroup.zig");
pub const PhantomBattleBadgeReward = @import("tables/PhantomBattleBadgeReward.zig");
pub const PhantomBattleBuff = @import("tables/PhantomBattleBuff.zig");
pub const PhantomBattleCard = @import("tables/PhantomBattleCard.zig");
pub const PhantomBattleCardEffect = @import("tables/PhantomBattleCardEffect.zig");
pub const PhantomBattleCardElement = @import("tables/PhantomBattleCardElement.zig");
pub const PhantomBattleCardFilter = @import("tables/PhantomBattleCardFilter.zig");
pub const PhantomBattleCardGroup = @import("tables/PhantomBattleCardGroup.zig");
pub const PhantomBattleCardGroupInfo = @import("tables/PhantomBattleCardGroupInfo.zig");
pub const PhantomBattleCardReward = @import("tables/PhantomBattleCardReward.zig");
pub const PhantomBattleCardRole = @import("tables/PhantomBattleCardRole.zig");
pub const PhantomBattleCardSlotSort = @import("tables/PhantomBattleCardSlotSort.zig");
pub const PhantomBattleChallenge = @import("tables/PhantomBattleChallenge.zig");
pub const PhantomBattleCondition = @import("tables/PhantomBattleCondition.zig");
pub const PhantomBattleConditionGroup = @import("tables/PhantomBattleConditionGroup.zig");
pub const PhantomBattleCount = @import("tables/PhantomBattleCount.zig");
pub const PhantomBattleCountType = @import("tables/PhantomBattleCountType.zig");
pub const PhantomBattleDialog = @import("tables/PhantomBattleDialog.zig");
pub const PhantomBattleEntry = @import("tables/PhantomBattleEntry.zig");
pub const PhantomBattleFactor = @import("tables/PhantomBattleFactor.zig");
pub const PhantomBattleFourCTask = @import("tables/PhantomBattleFourCTask.zig");
pub const PhantomBattleGuide = @import("tables/PhantomBattleGuide.zig");
pub const PhantomBattleGym = @import("tables/PhantomBattleGym.zig");
pub const PhantomBattleIntegrationLv = @import("tables/PhantomBattleIntegrationLv.zig");
pub const PhantomBattleMapParam = @import("tables/PhantomBattleMapParam.zig");
pub const PhantomBattleMasterLevel = @import("tables/PhantomBattleMasterLevel.zig");
pub const PhantomBattleMasterTitle = @import("tables/PhantomBattleMasterTitle.zig");
pub const PhantomBattleNPC = @import("tables/PhantomBattleNPC.zig");
pub const PhantomBattleRecord = @import("tables/PhantomBattleRecord.zig");
pub const PhantomBattleRecordGroup = @import("tables/PhantomBattleRecordGroup.zig");
pub const PhantomBattleSkill = @import("tables/PhantomBattleSkill.zig");
pub const PhantomBattleTask = @import("tables/PhantomBattleTask.zig");
pub const PhantomBattleTaskTab = @import("tables/PhantomBattleTaskTab.zig");
pub const PhantomBattleWeekExp = @import("tables/PhantomBattleWeekExp.zig");
pub const PhantomBattleWinSeq = @import("tables/PhantomBattleWinSeq.zig");
pub const PinballActivity = @import("tables/PinballActivity.zig");
pub const PinballAttr = @import("tables/PinballAttr.zig");
pub const PinballAvgStyleConfig = @import("tables/PinballAvgStyleConfig.zig");
pub const PinballBdConfig = @import("tables/PinballBdConfig.zig");
pub const PinballBuffConfig = @import("tables/PinballBuffConfig.zig");
pub const PinballChapterConfig = @import("tables/PinballChapterConfig.zig");
pub const PinballClassConfig = @import("tables/PinballClassConfig.zig");
pub const PinballCommonItem = @import("tables/PinballCommonItem.zig");
pub const PinballCreature = @import("tables/PinballCreature.zig");
pub const PinballDailyConfig = @import("tables/PinballDailyConfig.zig");
pub const PinballDamage = @import("tables/PinballDamage.zig");
pub const PinballDeathrattle = @import("tables/PinballDeathrattle.zig");
pub const PinballEffect = @import("tables/PinballEffect.zig");
pub const PinballEntityTest = @import("tables/PinballEntityTest.zig");
pub const PinballLevelConfig = @import("tables/PinballLevelConfig.zig");
pub const PinballLevelTarget = @import("tables/PinballLevelTarget.zig");
pub const PinballMonster = @import("tables/PinballMonster.zig");
pub const PinballMonsterAttr = @import("tables/PinballMonsterAttr.zig");
pub const PinballMonsterRiskType = @import("tables/PinballMonsterRiskType.zig");
pub const PinballMonsterSkillDisplay = @import("tables/PinballMonsterSkillDisplay.zig");
pub const PinballMonsterType = @import("tables/PinballMonsterType.zig");
pub const PinballPropertyIndex = @import("tables/PinballPropertyIndex.zig");
pub const PinballRank = @import("tables/PinballRank.zig");
pub const PinballRoleConfig = @import("tables/PinballRoleConfig.zig");
pub const PinballRoleLevelConfig = @import("tables/PinballRoleLevelConfig.zig");
pub const PinballSkillDisplayConfig = @import("tables/PinballSkillDisplayConfig.zig");
pub const PinballSpawnConfig = @import("tables/PinballSpawnConfig.zig");
pub const PinballTask = @import("tables/PinballTask.zig");
pub const PinballWaveConfig = @import("tables/PinballWaveConfig.zig");
pub const PinballWeaponAttr = @import("tables/PinballWeaponAttr.zig");
pub const PinballWeaponConfig = @import("tables/PinballWeaponConfig.zig");
pub const PinballWeaponMainEntry = @import("tables/PinballWeaponMainEntry.zig");
pub const PinballWeaponQuality = @import("tables/PinballWeaponQuality.zig");
pub const PinballWeaponSubEntry = @import("tables/PinballWeaponSubEntry.zig");
pub const PinballWeaponType = @import("tables/PinballWeaponType.zig");
pub const PinballWorldConfig = @import("tables/PinballWorldConfig.zig");
pub const Popularity = @import("tables/Popularity.zig");
pub const Quest = @import("tables/Quest.zig");
pub const RegressBase = @import("tables/RegressBase.zig");
pub const RegressBonusReward = @import("tables/RegressBonusReward.zig");
pub const RegressDisposableReward = @import("tables/RegressDisposableReward.zig");
pub const RegressDoubleDrop = @import("tables/RegressDoubleDrop.zig");
pub const RegressEntry = @import("tables/RegressEntry.zig");
pub const RegressInvestigation = @import("tables/RegressInvestigation.zig");
pub const RegressMarkTime = @import("tables/RegressMarkTime.zig");
pub const RegressPayGift = @import("tables/RegressPayGift.zig");
pub const RegressQuest = @import("tables/RegressQuest.zig");
pub const RegressRecommend = @import("tables/RegressRecommend.zig");
pub const RegressRewards = @import("tables/RegressRewards.zig");
pub const RegressSignReward = @import("tables/RegressSignReward.zig");
pub const RegressTrialRole = @import("tables/RegressTrialRole.zig");
pub const RhythmActivity = @import("tables/RhythmActivity.zig");
pub const RhythmBg = @import("tables/RhythmBg.zig");
pub const RhythmEffect = @import("tables/RhythmEffect.zig");
pub const RhythmRole = @import("tables/RhythmRole.zig");
pub const RhythmShipAction = @import("tables/RhythmShipAction.zig");
pub const RhythmShipLevel = @import("tables/RhythmShipLevel.zig");
pub const RhythmShipPlanet = @import("tables/RhythmShipPlanet.zig");
pub const RhythmSubLevel = @import("tables/RhythmSubLevel.zig");
pub const RhythmTask = @import("tables/RhythmTask.zig");
pub const RhythmTaskTab = @import("tables/RhythmTaskTab.zig");
pub const RiskHarvestActivityInfo = @import("tables/RiskHarvestActivityInfo.zig");
pub const RiskHarvestArtifact = @import("tables/RiskHarvestArtifact.zig");
pub const RiskHarvestBuffGroup = @import("tables/RiskHarvestBuffGroup.zig");
pub const RiskHarvestDifficulty = @import("tables/RiskHarvestDifficulty.zig");
pub const RiskHarvestInst = @import("tables/RiskHarvestInst.zig");
pub const RiskHarvestScoreReward = @import("tables/RiskHarvestScoreReward.zig");
pub const RoleDevelopCurve = @import("tables/RoleDevelopCurve.zig");
pub const RoleDevelopType = @import("tables/RoleDevelopType.zig");
pub const RoverRogueActivity = @import("tables/RoverRogueActivity.zig");
pub const RoverRogueBless = @import("tables/RoverRogueBless.zig");
pub const RoverRogueBlessGroup = @import("tables/RoverRogueBlessGroup.zig");
pub const RoverRogueBlessRole = @import("tables/RoverRogueBlessRole.zig");
pub const RoverRogueCurrency = @import("tables/RoverRogueCurrency.zig");
pub const RoverRogueEffect = @import("tables/RoverRogueEffect.zig");
pub const RoverRogueEffectGroup = @import("tables/RoverRogueEffectGroup.zig");
pub const RoverRogueEffectType = @import("tables/RoverRogueEffectType.zig");
pub const RoverRogueEventChoice = @import("tables/RoverRogueEventChoice.zig");
pub const RoverRogueEventGroup = @import("tables/RoverRogueEventGroup.zig");
pub const RoverRogueGoods = @import("tables/RoverRogueGoods.zig");
pub const RoverRogueIncreaseType = @import("tables/RoverRogueIncreaseType.zig");
pub const RoverRogueIns = @import("tables/RoverRogueIns.zig");
pub const RoverRogueItem = @import("tables/RoverRogueItem.zig");
pub const RoverRogueLoot = @import("tables/RoverRogueLoot.zig");
pub const RoverRogueQuality = @import("tables/RoverRogueQuality.zig");
pub const RoverRogueRefresh = @import("tables/RoverRogueRefresh.zig");
pub const RoverRogueReward = @import("tables/RoverRogueReward.zig");
pub const RoverRogueRoad = @import("tables/RoverRogueRoad.zig");
pub const RoverRogueRole = @import("tables/RoverRogueRole.zig");
pub const RoverRogueRoleEnhance = @import("tables/RoverRogueRoleEnhance.zig");
pub const RoverRogueRoleType = @import("tables/RoverRogueRoleType.zig");
pub const RoverRogueRoom = @import("tables/RoverRogueRoom.zig");
pub const RoverRogueRoomReward = @import("tables/RoverRogueRoomReward.zig");
pub const RoverRogueRoomType = @import("tables/RoverRogueRoomType.zig");
pub const RoverRogueShop = @import("tables/RoverRogueShop.zig");
pub const RoverRogueTalentTree = @import("tables/RoverRogueTalentTree.zig");
pub const ScoreReward = @import("tables/ScoreReward.zig");
pub const Sort = @import("tables/Sort.zig");
pub const SpringFestival = @import("tables/SpringFestival.zig");
pub const SpringFestivalArea = @import("tables/SpringFestivalArea.zig");
pub const SpringFestivalAreaCamera = @import("tables/SpringFestivalAreaCamera.zig");
pub const SpringFestivalMainTask = @import("tables/SpringFestivalMainTask.zig");
pub const SpringFestivalReward = @import("tables/SpringFestivalReward.zig");
pub const SpringFestivalRewardTab = @import("tables/SpringFestivalRewardTab.zig");
pub const SpringFestivalScoreReward = @import("tables/SpringFestivalScoreReward.zig");
pub const SpringFestivalSkipEntry = @import("tables/SpringFestivalSkipEntry.zig");
pub const SpringFestivalSubTask = @import("tables/SpringFestivalSubTask.zig");
pub const SpringFestivalUnlock = @import("tables/SpringFestivalUnlock.zig");
pub const State = @import("tables/State.zig");
pub const SurvivorsActivityConfig = @import("tables/SurvivorsActivityConfig.zig");
pub const SurvivorsCombo = @import("tables/SurvivorsCombo.zig");
pub const SurvivorsDeathrattle = @import("tables/SurvivorsDeathrattle.zig");
pub const SurvivorsEffect = @import("tables/SurvivorsEffect.zig");
pub const SurvivorsGoldenCoin = @import("tables/SurvivorsGoldenCoin.zig");
pub const SurvivorsItem = @import("tables/SurvivorsItem.zig");
pub const SurvivorsLevel = @import("tables/SurvivorsLevel.zig");
pub const SurvivorsMainWeight = @import("tables/SurvivorsMainWeight.zig");
pub const SurvivorsMonsterBody = @import("tables/SurvivorsMonsterBody.zig");
pub const SurvivorsMonsterType = @import("tables/SurvivorsMonsterType.zig");
pub const SurvivorsProperty = @import("tables/SurvivorsProperty.zig");
pub const SurvivorsQuality = @import("tables/SurvivorsQuality.zig");
pub const SurvivorsRole = @import("tables/SurvivorsRole.zig");
pub const SurvivorsRoleEvolve = @import("tables/SurvivorsRoleEvolve.zig");
pub const SurvivorsRoleLv = @import("tables/SurvivorsRoleLv.zig");
pub const SurvivorsScoreReward = @import("tables/SurvivorsScoreReward.zig");
pub const SurvivorsTalentEffect = @import("tables/SurvivorsTalentEffect.zig");
pub const SurvivorsTalentTree = @import("tables/SurvivorsTalentTree.zig");
pub const SurvivorsTask = @import("tables/SurvivorsTask.zig");
pub const SurvivorsTemplate = @import("tables/SurvivorsTemplate.zig");
pub const SurvivorsWave = @import("tables/SurvivorsWave.zig");
pub const SurvivorsWeapon = @import("tables/SurvivorsWeapon.zig");
pub const SurvivorsWeaponEvolve = @import("tables/SurvivorsWeaponEvolve.zig");
pub const SurvivorsWeaponLv = @import("tables/SurvivorsWeaponLv.zig");
pub const TakeWeedsDifficulty = @import("tables/TakeWeedsDifficulty.zig");
pub const Tetris = @import("tables/Tetris.zig");
pub const TetrisGem = @import("tables/TetrisGem.zig");
pub const TetrisMap = @import("tables/TetrisMap.zig");
pub const TetrisPreset = @import("tables/TetrisPreset.zig");
pub const TetrisSetting = @import("tables/TetrisSetting.zig");
pub const TetrisShape = @import("tables/TetrisShape.zig");
pub const TetrisShapeConfig = @import("tables/TetrisShapeConfig.zig");
pub const TetrisStyleConfig = @import("tables/TetrisStyleConfig.zig");
pub const TimePointRewardConfig = @import("tables/TimePointRewardConfig.zig");
pub const TotalTopUpReward = @import("tables/TotalTopUpReward.zig");
pub const TotalTopUpRoleViewConfig = @import("tables/TotalTopUpRoleViewConfig.zig");
pub const TotalTopUpRotation = @import("tables/TotalTopUpRotation.zig");
pub const TotalTopUpScore = @import("tables/TotalTopUpScore.zig");
pub const TotalTopUpViewConfig = @import("tables/TotalTopUpViewConfig.zig");
pub const TrackMoonActivity = @import("tables/TrackMoonActivity.zig");
pub const TrackMoonEntrust = @import("tables/TrackMoonEntrust.zig");
pub const TrackMoonHandbookReward = @import("tables/TrackMoonHandbookReward.zig");
pub const TrackMoonMemory = @import("tables/TrackMoonMemory.zig");
pub const TrackMoonTarget = @import("tables/TrackMoonTarget.zig");
pub const TrackMoonTargetType = @import("tables/TrackMoonTargetType.zig");
pub const TrainRoleDialog = @import("tables/TrainRoleDialog.zig");
pub const TrapDefenseActivity = @import("tables/TrapDefenseActivity.zig");
pub const TrapDefenseAttributeShow = @import("tables/TrapDefenseAttributeShow.zig");
pub const TrapDefenseAuxiliary = @import("tables/TrapDefenseAuxiliary.zig");
pub const TrapDefenseAuxiliaryType = @import("tables/TrapDefenseAuxiliaryType.zig");
pub const TrapDefenseBaseConfig = @import("tables/TrapDefenseBaseConfig.zig");
pub const TrapDefenseBatchConfig = @import("tables/TrapDefenseBatchConfig.zig");
pub const TrapDefenseBd = @import("tables/TrapDefenseBd.zig");
pub const TrapDefenseBdBuff = @import("tables/TrapDefenseBdBuff.zig");
pub const TrapDefenseBdDraw = @import("tables/TrapDefenseBdDraw.zig");
pub const TrapDefenseBdGroup = @import("tables/TrapDefenseBdGroup.zig");
pub const TrapDefenseBuilding = @import("tables/TrapDefenseBuilding.zig");
pub const TrapDefenseBuildingTabType = @import("tables/TrapDefenseBuildingTabType.zig");
pub const TrapDefenseBuildingType = @import("tables/TrapDefenseBuildingType.zig");
pub const TrapDefenseCsvConfig = @import("tables/TrapDefenseCsvConfig.zig");
pub const TrapDefenseDeathrattle = @import("tables/TrapDefenseDeathrattle.zig");
pub const TrapDefenseGaining = @import("tables/TrapDefenseGaining.zig");
pub const TrapDefenseGoldenCoin = @import("tables/TrapDefenseGoldenCoin.zig");
pub const TrapDefenseItem = @import("tables/TrapDefenseItem.zig");
pub const TrapDefenseItemShop = @import("tables/TrapDefenseItemShop.zig");
pub const TrapDefenseMap = @import("tables/TrapDefenseMap.zig");
pub const TrapDefenseMonster = @import("tables/TrapDefenseMonster.zig");
pub const TrapDefenseMonsterBody = @import("tables/TrapDefenseMonsterBody.zig");
pub const TrapDefenseMonsterGroupConfig = @import("tables/TrapDefenseMonsterGroupConfig.zig");
pub const TrapDefenseMonsterRisk = @import("tables/TrapDefenseMonsterRisk.zig");
pub const TrapDefenseMonsterTag = @import("tables/TrapDefenseMonsterTag.zig");
pub const TrapDefenseMonsterType = @import("tables/TrapDefenseMonsterType.zig");
pub const TrapDefenseReward = @import("tables/TrapDefenseReward.zig");
pub const TrapDefenseSpecialCell = @import("tables/TrapDefenseSpecialCell.zig");
pub const TrapDefenseSpecialCellType = @import("tables/TrapDefenseSpecialCellType.zig");
pub const TrapDefenseSpecialReward = @import("tables/TrapDefenseSpecialReward.zig");
pub const TrapDefenseTech = @import("tables/TrapDefenseTech.zig");
pub const TrapDefenseWave = @import("tables/TrapDefenseWave.zig");
pub const WorldProgressCurve = @import("tables/WorldProgressCurve.zig");
pub const RoleTowerBranch = @import("tables/RoleTowerBranch.zig");
pub const RoleTowerBuff = @import("tables/RoleTowerBuff.zig");
pub const RoleTowerCond = @import("tables/RoleTowerCond.zig");
pub const RoleTowerEchoLevel = @import("tables/RoleTowerEchoLevel.zig");
pub const RoleTowerFloor = @import("tables/RoleTowerFloor.zig");
pub const RoleTowerLevel = @import("tables/RoleTowerLevel.zig");
pub const RoleTowerLevelGroup = @import("tables/RoleTowerLevelGroup.zig");
pub const RoleTowerParam = @import("tables/RoleTowerParam.zig");
pub const RoleTowerReward = @import("tables/RoleTowerReward.zig");
pub const RoleTowerRewardTab = @import("tables/RoleTowerRewardTab.zig");
pub const RoleTowerRole = @import("tables/RoleTowerRole.zig");
pub const RoleTowerScoreReward = @import("tables/RoleTowerScoreReward.zig");
pub const RoleTowerStage = @import("tables/RoleTowerStage.zig");
pub const RoleTowerStar = @import("tables/RoleTowerStar.zig");
pub const RoleTowerStarGroup = @import("tables/RoleTowerStarGroup.zig");
pub const RoleTowerToken = @import("tables/RoleTowerToken.zig");
pub const RoleTowerTokenType = @import("tables/RoleTowerTokenType.zig");
pub const RoleTowerTokenZone = @import("tables/RoleTowerTokenZone.zig");
pub const RoleTowerWave = @import("tables/RoleTowerWave.zig");
pub const TowerGuide = @import("tables/TowerGuide.zig");
pub const Artemis = @import("tables/Artemis.zig");
pub const CiacconaActivityConfig = @import("tables/CiacconaActivityConfig.zig");
pub const CiacconaActivityReward = @import("tables/CiacconaActivityReward.zig");
pub const CiacconaGalChapter = @import("tables/CiacconaGalChapter.zig");
pub const CiacconaGalChoice = @import("tables/CiacconaGalChoice.zig");
pub const CiacconaGalSubEnding = @import("tables/CiacconaGalSubEnding.zig");
pub const CiacconaGalEnding = @import("tables/CiacconaGalEnding.zig");
pub const CiacconaChapterSlot = @import("tables/CiacconaChapterSlot.zig");
pub const CiacconaGalStep = @import("tables/CiacconaGalStep.zig");
pub const RogueWhiteCat = @import("tables/RogueWhiteCat.zig");
pub const RogueWhiteCatInst = @import("tables/RogueWhiteCatInst.zig");
pub const RogueWhiteCatReward = @import("tables/RogueWhiteCatReward.zig");
pub const RogueWhiteCatBossReward = @import("tables/RogueWhiteCatBossReward.zig");
pub const RacingBetsSeason = @import("tables/RacingBetsSeason.zig");
pub const RacingBetsMatch = @import("tables/RacingBetsMatch.zig");
pub const RacingBetsGroupMatch = @import("tables/RacingBetsGroupMatch.zig");
pub const RacingBetsLegMatches = @import("tables/RacingBetsLegMatches.zig");
pub const RacingBetsReward = @import("tables/RacingBetsReward.zig");
pub const InfrActivityTask = @import("tables/InfrActivityTask.zig");
pub const InfrV2Level = @import("tables/InfrV2Level.zig");
pub const InfrV2Reward = @import("tables/InfrV2Reward.zig");
pub const InfrV2ScoreReward = @import("tables/InfrV2ScoreReward.zig");
pub const InfrArchiveTask = @import("tables/InfrArchiveTask.zig");
pub const InfrPhoneTask = @import("tables/InfrPhoneTask.zig");
pub const TowerDefenceInstance = @import("tables/TowerDefenceInstance.zig");
pub const TowerDefenceReward = @import("tables/TowerDefenceReward.zig");
pub const TowerDefenceMapMark = @import("tables/TowerDefenceMapMark.zig");
pub const FlagChallengeActivity = @import("tables/FlagChallengeActivity.zig");
pub const FlagChallengeArea = @import("tables/FlagChallengeArea.zig");
pub const FlagChallengeLevel = @import("tables/FlagChallengeLevel.zig");
pub const FlagChallengeTask = @import("tables/FlagChallengeTask.zig");
pub const FlagChallengeRoleLevel = @import("tables/FlagChallengeRoleLevel.zig");
pub const MoraleArea = @import("tables/MoraleArea.zig");
pub const MoralePlay = @import("tables/MoralePlay.zig");
pub const MoraleFlagType = @import("tables/MoraleFlagType.zig");
pub const MoraleKeepLevel = @import("tables/MoraleKeepLevel.zig");
pub const MoraleLevel = @import("tables/MoraleLevel.zig");
pub const FlagStronghold = @import("tables/FlagStronghold.zig");
pub const RogueResEndAward = @import("tables/RogueResEndAward.zig");
pub const RogueResCollection = @import("tables/RogueResCollection.zig");
pub const CircumFluenceTask = @import("tables/CircumFluenceTask.zig");
pub const SolarSchoolTask = @import("tables/SolarSchoolTask.zig");
pub const GameplayTagParentTable = Table(GameplayTagParent, "Id");
pub const GameplayTagRemapTable = Table(GameplayTagRemap, "RawId");

pub const CommonParam = struct {
    renew_energy_timespan: i64 = 0,
    renew_energy_limit: i32 = 0,
    store_energy_limit: i32 = 0,
    store_energy_timespan: i64 = 0,
    charge_energy_limit: i32 = 0,
    player_max_level: i32 = 0,
    world_level_change_cd: i64 = 0,
    world_level_change_conditon_level: i32 = 0,
    PhantomRefiningCount: i32 = 0,
    PhantomRefiningMaxCount: i32 = 0,
    PhantomExpReturnRatio: std.json.Value = .null,
    PhantomDirectRefiningQuality: i32 = 0,
    PhantomDirectRefiningWeekTimes: i32 = 0,
    PhantomDirectRefiningFetterUnlockCost: []const i32 = &.{},
    CalabashExpItemId: i32 = 0,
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
    LivenessTaskCount: i32 = 0,
    LivenessItemId: i32 = 0,
    WeeklyChallengeScoreId: i32 = 0,
    BattlePassSettleMail: i32 = 0,
    BattlePassSettleMailMaxTime: i32 = 0,
    MotorExpItemId: i32 = 0,
    MotorcycleSingleStrengthValue: i32 = 0,
    MotorExpMonsterDropDailyLimit: i32 = 0,
    MailBindReward: i32 = 0,
    MailBindRewardCloseDay: i32 = 0,
    MonthCardDailyItemId: i32 = 0,
    MonthCardDailyItemCount: i32 = 0,
    MonthCardItemId: i32 = 0,
    MonthCardMaxDays: i32 = 0,
    MonthCardPayItemId: i32 = 0,
    MonthCardRewardId: i32 = 0,
};

arena: ArenaAllocator,
common_params: CommonParam = .{},
role_info: Table(RoleInfo, "Id"),
role_be_hit_map: Table(RoleBeHitMap, "Id"),
main_role_config: Table(MainRoleConfig, "Id"),
base_property: Table(BaseProperty, "Id"),
function_condition: Table(FunctionCondition, "FunctionId"),
condition: Table(Condition, "Id"),
condition_group: Table(ConditionGroup, "Id"),
role_property_growth: Table(RolePropertyGrowth, "Id"),
monster_property_growth: Table(MonsterPropertyGrowth, "Id"),
instance_dungeon: Table(InstanceDungeon, "Id"),
exchange_reward: Table(ExchangeReward, "Id"),
exchange_shared: Table(ExchangeShared, "Id"),
instance_enter_control: Table(InstanceEnterControl, "Id"),
instance_dungeon_entrance: Table(InstanceDungeonEntrance, "Id"),
item_info: Table(ItemInfo, "Id"),
buff: Table(Buff, "Id"),
summon_cfg: Table(SummonCfg, "Id"),
model_config_preload: Table(ModelConfigPreload, "Id"),
character_part_config: Table(CharacterPartConfig, "ModelId"),
gameplay_tag_parent: GameplayTagParentTable,
gameplay_tag_remap: GameplayTagRemapTable,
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
role_level_consume: Table(RoleLevelConsume, "Id"),
role_exp_item: Table(RoleExpItem, "Id"),
skill_level: Table(SkillLevel, "Id"),
level_entity_config: Table(LevelEntityConfig, "EntityId"),
damage: Table(Damage, "Id"),
area: Table(Area, "AreaId"),
animal_handbook: Table(AnimalHandBook, "Id"),
monster_handbook: Table(MonsterHandBook, "Id"),
phantom_handbook: Table(PhantomHandBook, "Id"),
geography_handbook: Table(GeographyHandBook, "Id"),
item_handbook: Table(ItemHandBook, "Id"),
chip_handbook: Table(ChipHandBook, "Id"),
noun_handbook: Table(NounHandBook, "Id"),
photograph_handbook: Table(PhotographHandBook, "Id"),
plot_type: Table(PlotType, "Id"),
infr_v2_tree_build: Table(InfrV2TreeBuild, "Id"),
infr_road_build: Table(InfrRoadBuild, "Id"),
teleporter: Table(Teleporter, "Id"),
activity: Table(Activity, "Id"),
activity_sign: Table(ActivitySign, "Id"),
realm_between_config: Table(RealmBetweenConfig, "ActivityId"),
realm_between_task: Table(RealmBetweenTask, "TaskId"),
realm_between_area: Table(RealmBetweenArea, "Id"),
realm_between_challenge: Table(RealmBetweenChallenge, "Id"),
realm_between_level_exp: Table(RealmBetweenLevelExp, "Id"),
realm_between_phantom_gain: Table(RealmBetweenPhantomGain, "Id"),
road_book_config: Table(RoadBookConfig, "ActivityId"),
road_book_task: Table(RoadBookTask, "TaskId"),
road_book_area: Table(RoadBookArea, "Id"),
road_book_level_exp: Table(RoadBookLevelExp, "Id"),
road_book_phantom_gain: Table(RoadBookPhantomGain, "Id"),
motorcycle_challenge: Table(MotorcycleChallenge, "Id"),
map_travel_config: Table(MapTravelConfig, "ActivityId"),
travel_task: Table(TravelTask, "TaskId"),
travel_task_area: Table(TravelTaskArea, "Id"),
travel_phantom_quest: Table(TravelPhantomQuest, "Id"),
map_level_exp: Table(MapLevelExp, "Id"),
phantom_gain: Table(PhantomGain, "Id"),
soar_challenge: Table(SoarChallenge, "Id"),
role_trial_activity: Table(RoleTrialActivity, "Id"),
role_trial_info: Table(RoleTrialInfo, "Id"),
role_skin_trial_activity: Table(RoleSkinTrialActivity, "Id"),
role_skin_trial_info: Table(RoleSkinTrialInfo, "Id"),
time_of_day: Table(TimeOfDay, "Id"),
moon_phase_reward: Table(MoonPhaseReward, "Id"),
phase_of_moon: Table(PhaseOfMoon, "Id"),
moon_label: Table(MoonLabel, "Id"),
wuwu_task_package: Table(WuWuTaskPackage, "Id"),
wuwu_week_task: Table(WuWuWeekTask, "Id"),
daily_adventure_activity: Table(DailyAdventureActivity, "ActivityId"),
daily_adventure_task: Table(DailyAdventureTask, "TaskId"),
daily_adventure_point: Table(DailyAdventurePoint, "Id"),
match_three_level: Table(MatchThreeLevel, "Id"),
explore_activity_task: Table(ExploreActivityTask, "TaskId"),
turntable_info: Table(TurntableInfo, "Id"),
turntable_awards: Table(TurntableAwards, "Id"),
turntable_task: Table(TurntableTask, "TaskId"),
spring_sign: Table(SpringSign, "Id"),
spring_reward: Table(SpringReward, "Id"),
settle_reward: Table(SettleReward, "ActivityId"),
match_three_gameplay: Table(MatchThreeGameplay, "Id"),
match_three_goal: Table(MatchThreeGoal, "Id"),
liveness: Table(Liveness, "Id"),
liveness_task: Table(LivenessTask, "TaskId"),
battle_pass: Table(BattlePass, "Id"),
battle_pass_task: Table(BattlePassTask, "TaskId"),
battle_pass_reward: Table(BattlePassReward, "BattlePassId"),
tower_season: Table(TowerSeason, "Id"),
tower_difficulty: Table(TowerDifficulty, "Difficulty"),
tower_config: Table(TowerConfig, "Id"),
    tower_target: Table(TowerTarget, "Id"),
    tower_season_reward: Table(TowerSeasonReward, "Id"),
    tower_quick_pass: Table(TowerQuickPass, "Id"),
sheriff_zone: Table(SheriffZone, "Id"),
sheriff_anomaly: Table(SheriffAnomaly, "Id"),
sheriff_criminal: Table(SheriffCriminal, "Id"),
sheriff_clue: Table(SheriffClue, "Id"),
sheriff_progress: Table(SheriffProgress, "Id"),
sheriff_ending: Table(SheriffEnding, "Id"),
    sheriff_question_csv: Table(SheriffQuestionCsv, "Id"),
    sheriff_question_main_csv: Table(SheriffQuestionMainCsv, "Id"),
pay_shop: Table(PayShop, "Id"),
pay_shop_tab: Table(PayShopTab, "TabId"),
pay_shop_recommend: Table(PayShopRecommend, "Id"),
pay_gift: Table(PayGift, "Id"),
forge_formula: Table(ForgeFormula, "Id"),
forge_skill: Table(ForgeSkill, "Id"),
item_exchange_content: Table(ItemExchangeContent, "ItemId"),
item_exchange_limit: Table(ItemExchangeLimit, "ItemId"),
achievement_group: Table(AchievementGroup, "Id"),
achievement: Table(Achievement, "Id"),
achievement_star_level: Table(AchievementStarLevel, "Level"),
weather_switch: Table(WeatherSwitch, "Id"),
weather: Table(Weather, "Id"),
season_weather: Table(SeasonWeather, "Id"),
pay: Table(Pay, "Id"),
pay_item: Table(PayItem, "Id"),
map_fog: Table(MapFog, "Fog"),
multi_map: Table(MultiMap, "Id"),
map_block_info: Table(MapBlockInfo, "BlockId"),
explore_progress_reward: Table(ExploreProgressReward, "Id"),
explore_progress: Table(ExploreProgress, "Id"),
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
motion: Table(Motion, "Id"),
guide_group: Table(GuideGroup, "Id"),
guide_tutorial: Table(GuideTutorial, "Id"),
adventure_task: Table(AdventureTask, "Id"),
adventure_task_chapter: Table(AdventureTaskChapter, "Id"),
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
phantom_main_property: Table(PhantomMainProperty, "Id"),
phantom_main_prop_item: Table(PhantomMainPropItem, "Id"),
phantom_sub_property: Table(PhantomSubProperty, "Id"),
phantom_rarity: Table(PhantomRarity, "Rare"),
phantom_quality: Table(PhantomQuality, "Quality"),
phantom_growth: Table(PhantomGrowth, "Id"),
phantom_level: Table(PhantomLevel, "Id"),
phantom_exp_item: Table(PhantomExpItem, "ItemId"),
phantom_vice_polish_config: Table(PhantomVicePolishConfig, "PropCount"),
refine_recommend: Table(RefineRecommend, "Id"),
phantom_direct_refining: Table(PhantomDirectRefining, "Id"),
photo_memory_topic: Table(PhotoMemoryTopic, "Id"),
photo_memory_collect: Table(PhotoMemoryCollect, "Id"),
role_dev_pros_list: Table(RoleDevProsList, "Id"),
role_dev_pros_project: Table(RoleDevProsProject, "Id"),
calabash_level: Table(CalabashLevel, "Level"),
calabash_develop_reward: Table(CalabashDevelopReward, "MonsterId"),
calabash_develop_condition: Table(CalabashDevelopCondition, "Id"),
phantom_collect_activity: Table(PhantomCollectActivity, "Id"),
phantom_manage_plan_config: Table(PhantomManagePlanConfig, "Id"),
phantom_manage_plan_v2: Table(PhantomManagePlanV2, "Id"),
shop_info: Table(ShopInfo, "Id"),
shop_fixed: Table(ShopFixed, "Id"),
calabash_skin: Table(CalabashSkin, "Id"),
drop_package: Table(DropPackage, "Id"),
player_exp: Table(PlayerExp, "PlayerLevel"),
world_level: Table(WorldLevel, "Id"),
weekly_frame_award: Table(WeeklyFrameAward, "Id"),
weekly_frame_help: Table(WeeklyFrameHelp, "Id"),
rogue_weekly_cycle: Table(RogueWeeklyCycle, "Id"),
rogue_season: Table(RogueSeason, "Id"),
rogue_weekly_reward: Table(RogueWeeklyReward, "Id"),
week_card: Table(WeekCard, "Id"),
week_card_content: Table(WeekCardContent, "Id"),
month_card_content: Table(MonthCardContent, "Id"),
scratch_card_activity: Table(ScratchCardActivityRe, "Id"),
scratch_card_round: Table(ScratchCardRoundRe, "RoundId"),
scratch_card_times: Table(ScratchCardTimesRe, "TaskId"),
scratch_card_reward: Table(ScratchCardRewardRe, "Id"),
time_point_reward_activity: Table(TimePointRewardActivity, "Id"),
advertising_page_info: Table(AdvertisingPageInfo, "Id"),
role_gift_config: Table(RoleGiftConfig, "Id"),
track_moon_phase_activity: Table(TrackMoonPhaseActivity, "Id"),
linkage_reward: Table(LinkageReward, "Id"),
newbie_course: Table(NewbieCourse, "Id"),
newbie_course_v2: Table(NewbieCourseV2, "Id"),
newbie_main_act_tab: Table(NewbieMainActTab, "Id"),
newbie_main_act_task: Table(NewbieMainActTask, "Id"),
newbie_main_act_reward: Table(NewbieMainActReward, "Id"),
reward_config: Table(RewardConfig, "Id"),
level_play_data: Table(LevelPlayData, "LevelPlayId"),
level_play_mapping: Table(LevelPlayInfoMappingConfig, "Id"),
photo_fight_activity: Table(PhotoFightActivity, "Id"),
photo_fight_activity_group: Table(PhotoFightActivityGroup, "Id"),
photo_fight_reward: Table(PhotoFightReward, "Id"),
babel_tower_activity: Table(BabelTowerActivity, "ActivityId"),
babel_tower_level: Table(BabelTowerLevel, "Id"),
babel_tower_de_term: Table(BabelTowerDeTerm, "Id"),
babel_tower_de_term_mutex: Table(BabelTowerDeTermMutex, "Id"),
babel_tower_buff: Table(BabelTowerBuff, "Id"),
babel_tower_task: Table(BabelTowerTask, "TaskId"),
babel_tower_daily_task: Table(BabelTowerDailyTask, "TaskId"),
babel_tower_difficulty: Table(BabelTowerDifficulty, "Id"),
babel_tower_quick: Table(BabelTowerQuick, "Id"),
slash_and_tower_cfg: Table(SlashAndTowerCfg, "Id"),
slash_and_tower_reward: Table(SlashAndTowerReward, "Id"),
slash_and_tower_season: Table(SlashAndTowerSeason, "Id"),
monster_info: Table(MonsterInfo, "Id"),
slash_tower_stage_info: Table(SlashTowerStageInfo, "Id"),
    quest_branch_config: Table(QuestBranchConfig, "Id"),
    quest_branch_page_config: Table(QuestBranchPageConfig, "Id"),
    quest_branch_component_group: Table(QuestBranchComponentGroup, "Id"),
    quest_time_point_config: Table(QuestTimePointConfig, "Id"),
    quest_tree_chapter: Table(QuestTreeChapter, "Id"),
    quest_tree_node: Table(QuestTreeNode, "Id"),
    quest_tree_node_unlock: Table(QuestTreeNodeUnlock, "Id"),
    quest_review_entry: Table(QuestReviewEntry, "Id"),
    quest_review_tab: Table(QuestReviewTab, "Id"),
    quest_review_tree: Table(QuestReviewTree, "Id"),
    quest_review_line: Table(QuestReviewLine, "Id"),
    quest_review_node: Table(QuestReviewNode, "Id"),
    quest_data: Table(QuestData, "QuestId"),
    circum_fluence_task: Table(CircumFluenceTask, "Id"),
    solar_school_task: Table(SolarSchoolTask, "Id"),
    rogue_res_end_award: Table(RogueResEndAward, "Id"),
    rogue_res_collection: Table(RogueResCollection, "IdKey"),
    flag_stronghold: Table(FlagStronghold, "Id"),
    flag_challenge_activity: Table(FlagChallengeActivity, "ActivityId"),
    flag_challenge_area: Table(FlagChallengeArea, "Id"),
    flag_challenge_level: Table(FlagChallengeLevel, "Id"),
    flag_challenge_task: Table(FlagChallengeTask, "Id"),
    flag_challenge_role_level: Table(FlagChallengeRoleLevel, "Id"),
    morale_area: Table(MoraleArea, "Id"),
    morale_play: Table(MoralePlay, "Id"),
    morale_flag_type: Table(MoraleFlagType, "Id"),
    morale_keep_level: Table(MoraleKeepLevel, "Level"),
    morale_level: Table(MoraleLevel, "Level"),
    tower_guide: Table(TowerGuide, "Id"),
    artemis: Table(Artemis, "Id"),
    ciaccona_activity_config: Table(CiacconaActivityConfig, "Id"),
    ciaccona_activity_reward: Table(CiacconaActivityReward, "Id"),
    ciaccona_gal_chapter: Table(CiacconaGalChapter, "Id"),
    ciaccona_gal_choice: Table(CiacconaGalChoice, "Id"),
    ciaccona_gal_sub_ending: Table(CiacconaGalSubEnding, "Id"),
    ciaccona_gal_ending: Table(CiacconaGalEnding, "Id"),
    ciaccona_chapter_slot: Table(CiacconaChapterSlot, "Id"),
    ciaccona_gal_step: Table(CiacconaGalStep, "Id"),
    rogue_white_cat: Table(RogueWhiteCat, "Id"),
    rogue_white_cat_inst: Table(RogueWhiteCatInst, "Id"),
    rogue_white_cat_reward: Table(RogueWhiteCatReward, "Id"),
    rogue_white_cat_boss_reward: Table(RogueWhiteCatBossReward, "Id"),
    racing_bets_season: Table(RacingBetsSeason, "Id"),
    racing_bets_match: Table(RacingBetsMatch, "Id"),
    racing_bets_group_match: Table(RacingBetsGroupMatch, "Id"),
    racing_bets_leg_matches: Table(RacingBetsLegMatches, "Id"),
    racing_bets_reward: Table(RacingBetsReward, "Id"),
    infr_activity_task: Table(InfrActivityTask, "TaskId"),
    infr_v2_level: Table(InfrV2Level, "Level"),
    infr_v2_reward: Table(InfrV2Reward, "Id"),
    infr_v2_score_reward: Table(InfrV2ScoreReward, "Id"),
    infr_archive_task: Table(InfrArchiveTask, "TaskId"),
    infr_phone_task: Table(InfrPhoneTask, "TaskId"),
    tower_defence_instance: Table(TowerDefenceInstance, "Id"),
    tower_defence_reward: Table(TowerDefenceReward, "Id"),
    tower_defence_map_mark: Table(TowerDefenceMapMark, "ActivityId"),
    role_tower_branch: Table(RoleTowerBranch, "Id"),
    role_tower_buff: Table(RoleTowerBuff, "Id"),
    role_tower_cond: Table(RoleTowerCond, "Id"),
    role_tower_echo_level: Table(RoleTowerEchoLevel, "Id"),
    role_tower_floor: Table(RoleTowerFloor, "Id"),
    role_tower_level: Table(RoleTowerLevel, "Id"),
    role_tower_level_group: Table(RoleTowerLevelGroup, "Id"),
    role_tower_param: Table(RoleTowerParam, "ActivityId"),
    role_tower_reward: Table(RoleTowerReward, "Id"),
    role_tower_reward_tab: Table(RoleTowerRewardTab, "Id"),
    role_tower_role: Table(RoleTowerRole, "Id"),
    role_tower_score_reward: Table(RoleTowerScoreReward, "Id"),
    role_tower_stage: Table(RoleTowerStage, "Id"),
    role_tower_star: Table(RoleTowerStar, "Id"),
    role_tower_star_group: Table(RoleTowerStarGroup, "Id"),
    role_tower_token: Table(RoleTowerToken, "Id"),
    role_tower_token_type: Table(RoleTowerTokenType, "Id"),
    role_tower_token_zone: Table(RoleTowerTokenZone, "Id"),
    role_tower_wave: Table(RoleTowerWave, "Id"),
    abyss_activity: Table(AbyssActivity, "ActivityId"),
    abyss_cast_desc: Table(AbyssCastDesc, "Id"),
    abyss_inst: Table(AbyssInst, "Id"),
    abyss_item: Table(AbyssItem, "Id"),
    abyss_little_role: Table(AbyssLittleRole, "Id"),
    abyss_plugin_prop_desc: Table(AbyssPluginPropDesc, "Id"),
    abyss_quality: Table(AbyssQuality, "Id"),
    abyss_reward: Table(AbyssReward, "Id"),
    abyss_reward_tab: Table(AbyssRewardTab, "Id"),
    abyss_reward_type: Table(AbyssRewardType, "Id"),
    abyss_role_level: Table(AbyssRoleLevel, "Id"),
    abyss_role_slot: Table(AbyssRoleSlot, "Id"),
    abyss_room: Table(AbyssRoom, "Id"),
    abyss_route: Table(AbyssRoute, "Id"),
    abyss_settle: Table(AbyssSettle, "Id"),
    abyss_synthesis: Table(AbyssSynthesis, "Id"),
    anniversary_entrance: Table(AnniversaryEntrance, "Id"),
    avignon_stage: Table(AvignonStage, "Id"),
    avignon_task: Table(AvignonTask, "TaskId"),
    black_coast_theme_config: Table(BlackCoastThemeConfig, "ActivityId"),
    black_coast_theme_reward_re: Table(BlackCoastThemeRewardRe, "Id"),
    black_coast_theme_stage_re: Table(BlackCoastThemeStageRe, "Id"),
    black_coast_theme_task_re: Table(BlackCoastThemeTaskRe, "TaskId"),
    boss_piling_buff: Table(BossPilingBuff, "Id"),
    boss_piling_levels: Table(BossPilingLevels, "Id"),
    boss_piling_task: Table(BossPilingTask, "Id"),
    boss_rush_activity: Table(BossRushActivity, "Id"),
    boss_rush_buff: Table(BossRushBuff, "Id"),
    boss_rush_buff_desc: Table(BossRushBuffDesc, "Id"),
    boss_rush_map_mark: Table(BossRushMapMark, "ActivityId"),
    boss_rush_score: Table(BossRushScore, "Id"),
    boss_rush_task_config: Table(BossRushTaskConfig, "ActivityId"),
    boss_rush_task_tab: Table(BossRushTaskTab, "ActivityId"),
    boss_rush_timer: Table(BossRushTimer, "Id"),
    branch_line: Table(BranchLine, "Id"),
    brochure: Table(Brochure, "Id"),
    buff_group: Table(BuffGroup, "Id"),
    building: Table(Building, "Id"),
    building_up_grade_curve: Table(BuildingUpGradeCurve, "Id"),
    character: Table(Character, "Id"),
    consumptive_activity: Table(ConsumptiveActivity, "Id"),
    consumptive_task: Table(ConsumptiveTask, "Id"),
    consumptive_task_tab: Table(ConsumptiveTaskTab, "Id"),
    cornice_challenge: Table(CorniceChallenge, "Id"),
    cornice_quest: Table(CorniceQuest, "Id"),
    daemon_hack_config_csv: Table(DaemonHackConfigCsv, "Id"),
    dango: Table(Dango, "Id"),
    dango_brawl_activity: Table(DangoBrawlActivity, "ActivityId"),
    dango_brawl_buff: Table(DangoBrawlBuff, "Id"),
    dango_brawl_challenge: Table(DangoBrawlChallenge, "Id"),
    dango_brawl_damage_show: Table(DangoBrawlDamageShow, "Id"),
    dango_brawl_effect: Table(DangoBrawlEffect, "Id"),
    dango_brawl_item: Table(DangoBrawlItem, "Id"),
    dango_brawl_item_compose: Table(DangoBrawlItemCompose, "Id"),
    dango_brawl_item_quality: Table(DangoBrawlItemQuality, "Id"),
    dango_brawl_item_sub_type: Table(DangoBrawlItemSubType, "Id"),
    dango_brawl_item_type: Table(DangoBrawlItemType, "Id"),
    dango_brawl_level: Table(DangoBrawlLevel, "Id"),
    dango_brawl_object_template: Table(DangoBrawlObjectTemplate, "Id"),
    dango_brawl_occupation: Table(DangoBrawlOccupation, "Id"),
    dango_brawl_occupation_tag: Table(DangoBrawlOccupationTag, "Id"),
    dango_brawl_opponent: Table(DangoBrawlOpponent, "Id"),
    dango_brawl_passive_skill: Table(DangoBrawlPassiveSkill, "Id"),
    dango_brawl_pro_group: Table(DangoBrawlProGroup, "Id"),
    dango_brawl_reward: Table(DangoBrawlReward, "Id"),
    dango_brawl_reward_tab: Table(DangoBrawlRewardTab, "Id"),
    dango_brawl_role: Table(DangoBrawlRole, "Id"),
    dango_brawl_round: Table(DangoBrawlRound, "Id"),
    dango_brawl_score_reward: Table(DangoBrawlScoreReward, "Id"),
    dango_brawl_shop_evt: Table(DangoBrawlShopEvt, "Id"),
    dango_brawl_shop_refresh: Table(DangoBrawlShopRefresh, "Id"),
    dango_brawl_skill: Table(DangoBrawlSkill, "Id"),
    dango_broadcast: Table(DangoBroadcast, "Id"),
    dango_monopoly: Table(DangoMonopoly, "ActivityId"),
    dango_monopoly_board: Table(DangoMonopolyBoard, "BoardId"),
    dango_monopoly_dice: Table(DangoMonopolyDice, "DiceNum"),
    dango_monopoly_grid: Table(DangoMonopolyGrid, "Id"),
    dango_monopoly_map_point: Table(DangoMonopolyMapPoint, "Id"),
    dango_monopoly_property: Table(DangoMonopolyProperty, "Id"),
    dango_monopoly_property_type: Table(DangoMonopolyPropertyType, "PropertyType"),
    dango_monopoly_task: Table(DangoMonopolyTask, "TaskId"),
    dango_skill: Table(DangoSkill, "Id"),
    dango_skill_effect: Table(DangoSkillEffect, "Id"),
    dango_trash_talk: Table(DangoTrashTalk, "Id"),
    direct_train_activity: Table(DirectTrainActivity, "Id"),
    direct_train_highlight: Table(DirectTrainHighlight, "Id"),
    direct_train_main: Table(DirectTrainMain, "ActivityId"),
    direct_train_pro: Table(DirectTrainPro, "Id"),
    drinks_batching: Table(DrinksBatching, "Id"),
    drinks_dialog: Table(DrinksDialog, "Id"),
    drinks_drink_base: Table(DrinksDrinkBase, "Id"),
    drinks_drink_mix: Table(DrinksDrinkMix, "Id"),
    drinks_flavor_range: Table(DrinksFlavorRange, "Id"),
    drinks_flavor_type: Table(DrinksFlavorType, "Id"),
    drinks_ornament: Table(DrinksOrnament, "Id"),
    drinks_param: Table(DrinksParam, "Id"),
    drinks_require_list: Table(DrinksRequireList, "Id"),
    drinks_role_invite: Table(DrinksRoleInvite, "Id"),
    drinks_role_like_drink: Table(DrinksRoleLikeDrink, "Id"),
    drinks_step_config: Table(DrinksStepConfig, "Id"),
    drop_catch_drop_item: Table(DropCatchDropItem, "Id"),
    drop_catch_drop_pool: Table(DropCatchDropPool, "Id"),
    drop_catch_gameplay: Table(DropCatchGameplay, "Id"),
    drop_catch_reward: Table(DropCatchReward, "Id"),
    drop_catch_role: Table(DropCatchRole, "Id"),
    drop_catch_role_book: Table(DropCatchRoleBook, "Id"),
    edge_runner: Table(EdgeRunner, "Id"),
    edge_runner_lord_gym: Table(EdgeRunnerLordGym, "Id"),
    edge_runner_reward: Table(EdgeRunnerReward, "Id"),
    edge_runner_score_reward: Table(EdgeRunnerScoreReward, "Id"),
    edge_runner_tag: Table(EdgeRunnerTag, "Id"),
    edge_runner_trial: Table(EdgeRunnerTrial, "Id"),
    lord_gym: Table(LordGym, "Id"),
    lord_gym_entrance: Table(LordGymEntrance, "Id"),
    edge_runner_unlock: Table(EdgeRunnerUnlock, "Id"),
    encircle_challenge: Table(EncircleChallenge, "Id"),
    encircle_challenge_group: Table(EncircleChallengeGroup, "Id"),
    encircle_map: Table(EncircleMap, "Id"),
    encircle_map_item: Table(EncircleMapItem, "Id"),
    entrust_finish_dialog: Table(EntrustFinishDialog, "Id"),
    entrust_role: Table(EntrustRole, "Id"),
    entrust_role_level: Table(EntrustRoleLevel, "Id"),
    entrust_type: Table(EntrustType, "Id"),
    error_code: Table(ErrorCode, "Id"),
    evaluate: Table(Evaluate, "Id"),
    farm_gold_activity: Table(FarmGoldActivity, "Id"),
    farm_gold_difficulty: Table(FarmGoldDifficulty, "Id"),
    farm_gold_map_mark: Table(FarmGoldMapMark, "ActivityId"),
    farm_gold_recommend_tag: Table(FarmGoldRecommendTag, "Id"),
    farm_gold_score: Table(FarmGoldScore, "Id"),
    fishing_activity: Table(FishingActivity, "ActivityId"),
    fishing_activity_group: Table(FishingActivityGroup, "Id"),
    fishing_activity_limit_task: Table(FishingActivityLimitTask, "ActivityId"),
    fishing_activity_milestone: Table(FishingActivityMilestone, "Id"),
    fishing_cage: Table(FishingCage, "Id"),
    fishing_delivery: Table(FishingDelivery, "Id"),
    fishing_entrust: Table(FishingEntrust, "Id"),
    fishing_entrust_pool: Table(FishingEntrustPool, "Id"),
    fishing_entrust_type: Table(FishingEntrustType, "Id"),
    fishing_grid_item_shape: Table(FishingGridItemShape, "Id"),
    fishing_illustrated_reward: Table(FishingIllustratedReward, "Id"),
    fishing_item: Table(FishingItem, "Id"),
    fishing_manual_refresh: Table(FishingManualRefresh, "Id"),
    fishing_notice: Table(FishingNotice, "Id"),
    fishing_npc_perform: Table(FishingNpcPerform, "Id"),
    fishing_point: Table(FishingPoint, "Id"),
    fishing_port: Table(FishingPort, "Id"),
    fishing_position: Table(FishingPosition, "Id"),
    fishing_qte_config: Table(FishingQteConfig, "Id"),
    fishing_quality: Table(FishingQuality, "Id"),
    fishing_reputation: Table(FishingReputation, "Level"),
    fishing_ship_skin: Table(FishingShipSkin, "Id"),
    fishing_tag: Table(FishingTag, "Id"),
    fishing_tech: Table(FishingTech, "Id"),
    fishing_tech_effect: Table(FishingTechEffect, "Id"),
    floro_ranch_action: Table(FloroRanchAction, "Id"),
    floro_ranch_action_type: Table(FloroRanchActionType, "Id"),
    floro_ranch_activity: Table(FloroRanchActivity, "Id"),
    floro_ranch_audio: Table(FloroRanchAudio, "Id"),
    floro_ranch_buff: Table(FloroRanchBuff, "Id"),
    floro_ranch_buff_type: Table(FloroRanchBuffType, "Id"),
    floro_ranch_card: Table(FloroRanchCard, "Id"),
    floro_ranch_card_group: Table(FloroRanchCardGroup, "Id"),
    floro_ranch_card_weight: Table(FloroRanchCardWeight, "Id"),
    floro_ranch_choice_type: Table(FloroRanchChoiceType, "Id"),
    floro_ranch_currency: Table(FloroRanchCurrency, "Id"),
    floro_ranch_event: Table(FloroRanchEvent, "Id"),
    floro_ranch_event_group: Table(FloroRanchEventGroup, "Id"),
    floro_ranch_filter_type: Table(FloroRanchFilterType, "Id"),
    floro_ranch_ins: Table(FloroRanchIns, "Id"),
    floro_ranch_race: Table(FloroRanchRace, "Id"),
    floro_ranch_rarity: Table(FloroRanchRarity, "Id"),
    floro_ranch_refresh: Table(FloroRanchRefresh, "Id"),
    floro_ranch_reward: Table(FloroRanchReward, "Id"),
    floro_ranch_skill: Table(FloroRanchSkill, "Id"),
    floro_ranch_skill_type: Table(FloroRanchSkillType, "Id"),
    floro_ranch_sub_choice: Table(FloroRanchSubChoice, "Id"),
    floro_ranch_sub_ins: Table(FloroRanchSubIns, "Id"),
    floro_ranch_tag: Table(FloroRanchTag, "Id"),
    floro_ranch_task: Table(FloroRanchTask, "Id"),
    floro_ranch_task_tab: Table(FloroRanchTaskTab, "Id"),
    floro_ranch_tech: Table(FloroRanchTech, "Id"),
    floro_ranch_tech_effect: Table(FloroRanchTechEffect, "Id"),
    floro_ranch_terrain: Table(FloroRanchTerrain, "Id"),
    floro_ranch_toy: Table(FloroRanchToy, "Id"),
    floro_ranch_toy_weight: Table(FloroRanchToyWeight, "Id"),
    floro_ranch_unit_type: Table(FloroRanchUnitType, "Id"),
    floro_ranch_weekl_event_group: Table(FloroRanchWeeklEventGroup, "Id"),
    floro_ranch_weekly_choice: Table(FloroRanchWeeklyChoice, "Id"),
    floro_ranch_weekly_event: Table(FloroRanchWeeklyEvent, "Id"),
    furniture: Table(Furniture, "Id"),
    furniture_diy_tag: Table(FurnitureDiyTag, "Id"),
    furniture_filter_config: Table(FurnitureFilterConfig, "Id"),
    furniture_preset_config: Table(FurniturePresetConfig, "AreaId"),
    furniture_quality_config: Table(FurnitureQualityConfig, "Id"),
    giant_animation_register: Table(GiantAnimationRegister, "Id"),
    giant_delivery_reward: Table(GiantDeliveryReward, "Id"),
    giant_item: Table(GiantItem, "Id"),
    giant_item_access: Table(GiantItemAccess, "Id"),
    giant_level_unlock: Table(GiantLevelUnlock, "Id"),
    giant_response: Table(GiantResponse, "Id"),
    giant_total_progress: Table(GiantTotalProgress, "Id"),
    golem_crack: Table(GolemCrack, "Id"),
    guess_joker_ai_plot_config: Table(GuessJokerAIPlotConfig, "Id"),
    guess_joker_ai_config: Table(GuessJokerAiConfig, "RoleId"),
    guess_joker_level: Table(GuessJokerLevel, "Id"),
    guess_joker_param: Table(GuessJokerParam, "Key"),
    guess_joker_plot_config: Table(GuessJokerPlotConfig, "Id"),
    joker_deck: Table(JokerDeck, "Id"),
    joker_skill: Table(JokerSkill, "Id"),
    joker_skill_triggle: Table(JokerSkillTriggle, "Id"),
    kill_monsters_scores: Table(KillMonstersScores, "Id"),
    kurotato_activity_config: Table(KurotatoActivityConfig, "Id"),
    kurotato_build: Table(KurotatoBuild, "Id"),
    kurotato_character: Table(KurotatoCharacter, "Id"),
    kurotato_character_upgrade: Table(KurotatoCharacterUpgrade, "Id"),
    kurotato_deathrattle: Table(KurotatoDeathrattle, "Id"),
    kurotato_draw: Table(KurotatoDraw, "Id"),
    kurotato_drop: Table(KurotatoDrop, "Id"),
    kurotato_effect: Table(KurotatoEffect, "Id"),
    kurotato_exp: Table(KurotatoExp, "Id"),
    kurotato_formula: Table(KurotatoFormula, "Id"),
    kurotato_general_growth: Table(KurotatoGeneralGrowth, "Id"),
    kurotato_handbook: Table(KurotatoHandbook, "Id"),
    kurotato_item: Table(KurotatoItem, "Id"),
    kurotato_level: Table(KurotatoLevel, "Id"),
    kurotato_level_character: Table(KurotatoLevelCharacter, "Id"),
    kurotato_level_group: Table(KurotatoLevelGroup, "ActivityId"),
    kurotato_level_growth: Table(KurotatoLevelGrowth, "Id"),
    kurotato_level_second_group: Table(KurotatoLevelSecondGroup, "Id"),
    kurotato_limit_award: Table(KurotatoLimitAward, "Id"),
    kurotato_monster: Table(KurotatoMonster, "Id"),
    kurotato_monster_attribute: Table(KurotatoMonsterAttribute, "Id"),
    kurotato_monster_body: Table(KurotatoMonsterBody, "Id"),
    kurotato_monster_risk: Table(KurotatoMonsterRisk, "Id"),
    kurotato_monster_tag: Table(KurotatoMonsterTag, "Id"),
    kurotato_monster_type: Table(KurotatoMonsterType, "Id"),
    kurotato_property: Table(KurotatoProperty, "Id"),
    kurotato_quality: Table(KurotatoQuality, "Id"),
    kurotato_res_award: Table(KurotatoResAward, "Id"),
    kurotato_reward_tab: Table(KurotatoRewardTab, "Id"),
    kurotato_score_award: Table(KurotatoScoreAward, "Id"),
    kurotato_spawn: Table(KurotatoSpawn, "Id"),
    kurotato_structure: Table(KurotatoStructure, "Id"),
    kurotato_tag: Table(KurotatoTag, "Id"),
    kurotato_wave: Table(KurotatoWave, "Id"),
    kurotato_wave_level: Table(KurotatoWaveLevel, "Id"),
    kurotato_waypoints: Table(KurotatoWaypoints, "Id"),
    kurotato_weapon: Table(KurotatoWeapon, "Id"),
    kurotato_weapon_build: Table(KurotatoWeaponBuild, "Id"),
    kurotato_weapon_group: Table(KurotatoWeaponGroup, "Id"),
    line_cross_activity: Table(LineCrossActivity, "ActivityId"),
    line_cross_challenge: Table(LineCrossChallenge, "Id"),
    line_cross_entrance: Table(LineCrossEntrance, "Id"),
    line_cross_group: Table(LineCrossGroup, "GroupId"),
    long_shan_activity_config: Table(LongShanActivityConfig, "ActivityId"),
    long_shan_score_reward: Table(LongShanScoreReward, "Id"),
    long_shan_stage: Table(LongShanStage, "Id"),
    long_shan_task: Table(LongShanTask, "TaskId"),
    long_shan_ui_config: Table(LongShanUiConfig, "Id"),
    main_line: Table(MainLine, "Id"),
    motor_decal_preview: Table(MotorDecalPreview, "StickerId"),
    motor_decal_quest: Table(MotorDecalQuest, "TaskId"),
    motor_develop_activity: Table(MotorDevelopActivity, "ActivityId"),
    motor_develop_task: Table(MotorDevelopTask, "ActivityId"),
    motor_fight_activity: Table(MotorFightActivity, "Id"),
    motor_fight_attr: Table(MotorFightAttr, "Id"),
    motor_fight_attr_show: Table(MotorFightAttrShow, "Id"),
    motor_fight_boss_drop: Table(MotorFightBossDrop, "GroupId"),
    motor_fight_boss_refresh: Table(MotorFightBossRefresh, "Id"),
    motor_fight_buff_effect: Table(MotorFightBuffEffect, "Id"),
    motor_fight_buff_gate: Table(MotorFightBuffGate, "Id"),
    motor_fight_buff_gate_refresh: Table(MotorFightBuffGateRefresh, "Id"),
    motor_fight_collection: Table(MotorFightCollection, "Id"),
    motor_fight_condition: Table(MotorFightCondition, "ConditionId"),
    motor_fight_item: Table(MotorFightItem, "Id"),
    motor_fight_item_type: Table(MotorFightItemType, "Id"),
    motor_fight_level: Table(MotorFightLevel, "Id"),
    motor_fight_level_type: Table(MotorFightLevelType, "Id"),
    motor_fight_main_level: Table(MotorFightMainLevel, "LevelId"),
    motor_fight_monster_drop: Table(MotorFightMonsterDrop, "GroupId"),
    motor_fight_monster_refresh: Table(MotorFightMonsterRefresh, "Id"),
    motor_fight_quality: Table(MotorFightQuality, "Id"),
    motor_fight_rank: Table(MotorFightRank, "Id"),
    motor_fight_role: Table(MotorFightRole, "Id"),
    motor_fight_sub_level: Table(MotorFightSubLevel, "SubLevelId"),
    motor_fight_talent: Table(MotorFightTalent, "Id"),
    motor_fight_task: Table(MotorFightTask, "Id"),
    motor_fight_task_tab: Table(MotorFightTaskTab, "Id"),
    motor_fight_wave: Table(MotorFightWave, "WaveId"),
    motor_fight_wave_group: Table(MotorFightWaveGroup, "GroupId"),
    motor_linkage_quest: Table(MotorLinkageQuest, "TaskId"),
    motor_online_buff: Table(MotorOnlineBuff, "Id"),
    motor_online_role_skin: Table(MotorOnlineRoleSkin, "RoleSkinId"),
    motor_parkour: Table(MotorParkour, "Id"),
    motor_parkour_npc: Table(MotorParkourNPC, "Id"),
    motor_parkour_rank: Table(MotorParkourRank, "Id"),
    motor_parkour_record: Table(MotorParkourRecord, "Id"),
    motor_parkour_reward: Table(MotorParkourReward, "Id"),
    mow_tower_buff_re: Table(MowTowerBuffRe, "Id"),
    mow_tower_levels_re: Table(MowTowerLevelsRe, "Id"),
    mow_tower_reward_re: Table(MowTowerRewardRe, "Id"),
    new_tower_boss_buff: Table(NewTowerBossBuff, "Id"),
    new_tower_buff: Table(NewTowerBuff, "Id"),
    new_tower_level: Table(NewTowerLevel, "Id"),
    new_tower_medal: Table(NewTowerMedal, "Id"),
    new_tower_param: Table(NewTowerParam, "ActivityId"),
    new_tower_role: Table(NewTowerRole, "Id"),
    new_tower_score_level: Table(NewTowerScoreLevel, "Id"),
    new_tower_score_reward: Table(NewTowerScoreReward, "Id"),
    new_tower_season: Table(NewTowerSeason, "Id"),
    new_tower_season_award: Table(NewTowerSeasonAward, "Id"),
    new_tower_season_s_award: Table(NewTowerSeasonSAward, "Id"),
    new_tower_tag: Table(NewTowerTag, "Id"),
    new_tower_team_feature: Table(NewTowerTeamFeature, "Id"),
    new_tower_wave: Table(NewTowerWave, "Id"),
    online_motor_broadcast: Table(OnlineMotorBroadcast, "Id"),
    online_motor_global_task: Table(OnlineMotorGlobalTask, "Id"),
    online_motor_level: Table(OnlineMotorLevel, "Id"),
    online_motor_level_task: Table(OnlineMotorLevelTask, "Id"),
    person_progress_curve: Table(PersonProgressCurve, "Id"),
    phantom_battle_activity: Table(PhantomBattleActivity, "ActivityId"),
    phantom_battle_badge: Table(PhantomBattleBadge, "Id"),
    phantom_battle_badge_group: Table(PhantomBattleBadgeGroup, "ActivityId"),
    phantom_battle_badge_reward: Table(PhantomBattleBadgeReward, "Id"),
    phantom_battle_buff: Table(PhantomBattleBuff, "Id"),
    phantom_battle_card: Table(PhantomBattleCard, "Id"),
    phantom_battle_card_effect: Table(PhantomBattleCardEffect, "Id"),
    phantom_battle_card_element: Table(PhantomBattleCardElement, "Id"),
    phantom_battle_card_filter: Table(PhantomBattleCardFilter, "Id"),
    phantom_battle_card_group: Table(PhantomBattleCardGroup, "Id"),
    phantom_battle_card_group_info: Table(PhantomBattleCardGroupInfo, "Id"),
    phantom_battle_card_reward: Table(PhantomBattleCardReward, "Id"),
    phantom_battle_card_role: Table(PhantomBattleCardRole, "Id"),
    phantom_battle_card_slot_sort: Table(PhantomBattleCardSlotSort, "Id"),
    phantom_battle_challenge: Table(PhantomBattleChallenge, "Id"),
    phantom_battle_condition: Table(PhantomBattleCondition, "Id"),
    phantom_battle_condition_group: Table(PhantomBattleConditionGroup, "Id"),
    phantom_battle_count: Table(PhantomBattleCount, "Id"),
    phantom_battle_count_type: Table(PhantomBattleCountType, "Id"),
    phantom_battle_dialog: Table(PhantomBattleDialog, "Id"),
    phantom_battle_entry: Table(PhantomBattleEntry, "Id"),
    phantom_battle_factor: Table(PhantomBattleFactor, "Id"),
    phantom_battle_four_c_task: Table(PhantomBattleFourCTask, "CardId"),
    phantom_battle_guide: Table(PhantomBattleGuide, "Id"),
    phantom_battle_gym: Table(PhantomBattleGym, "Id"),
    phantom_battle_integration_lv: Table(PhantomBattleIntegrationLv, "Id"),
    phantom_battle_map_param: Table(PhantomBattleMapParam, "Id"),
    phantom_battle_master_level: Table(PhantomBattleMasterLevel, "Id"),
    phantom_battle_master_title: Table(PhantomBattleMasterTitle, "Id"),
    phantom_battle_npc: Table(PhantomBattleNPC, "Id"),
    phantom_battle_record: Table(PhantomBattleRecord, "Id"),
    phantom_battle_record_group: Table(PhantomBattleRecordGroup, "Id"),
    phantom_battle_skill: Table(PhantomBattleSkill, "Id"),
    phantom_battle_task: Table(PhantomBattleTask, "ActivityId"),
    phantom_battle_task_tab: Table(PhantomBattleTaskTab, "Id"),
    phantom_battle_week_exp: Table(PhantomBattleWeekExp, "Id"),
    phantom_battle_win_seq: Table(PhantomBattleWinSeq, "Id"),
    pinball_activity: Table(PinballActivity, "Id"),
    pinball_attr: Table(PinballAttr, "Id"),
    pinball_avg_style_config: Table(PinballAvgStyleConfig, "Id"),
    pinball_bd_config: Table(PinballBdConfig, "Id"),
    pinball_buff_config: Table(PinballBuffConfig, "BuffId"),
    pinball_chapter_config: Table(PinballChapterConfig, "Id"),
    pinball_class_config: Table(PinballClassConfig, "Id"),
    pinball_common_item: Table(PinballCommonItem, "Id"),
    pinball_creature: Table(PinballCreature, "Id"),
    pinball_daily_config: Table(PinballDailyConfig, "Id"),
    pinball_damage: Table(PinballDamage, "Id"),
    pinball_deathrattle: Table(PinballDeathrattle, "Id"),
    pinball_effect: Table(PinballEffect, "Id"),
    pinball_entity_test: Table(PinballEntityTest, "Id"),
    pinball_level_config: Table(PinballLevelConfig, "Id"),
    pinball_level_target: Table(PinballLevelTarget, "Id"),
    pinball_monster: Table(PinballMonster, "Id"),
    pinball_monster_attr: Table(PinballMonsterAttr, "Id"),
    pinball_monster_risk_type: Table(PinballMonsterRiskType, "Id"),
    pinball_monster_skill_display: Table(PinballMonsterSkillDisplay, "Id"),
    pinball_monster_type: Table(PinballMonsterType, "Id"),
    pinball_property_index: Table(PinballPropertyIndex, "Id"),
    pinball_rank: Table(PinballRank, "Id"),
    pinball_role_config: Table(PinballRoleConfig, "Id"),
    pinball_role_level_config: Table(PinballRoleLevelConfig, "Id"),
    pinball_skill_display_config: Table(PinballSkillDisplayConfig, "Id"),
    pinball_spawn_config: Table(PinballSpawnConfig, "Id"),
    pinball_task: Table(PinballTask, "Id"),
    pinball_wave_config: Table(PinballWaveConfig, "Id"),
    pinball_weapon_attr: Table(PinballWeaponAttr, "Id"),
    pinball_weapon_config: Table(PinballWeaponConfig, "Id"),
    pinball_weapon_main_entry: Table(PinballWeaponMainEntry, "Id"),
    pinball_weapon_quality: Table(PinballWeaponQuality, "Id"),
    pinball_weapon_sub_entry: Table(PinballWeaponSubEntry, "Id"),
    pinball_weapon_type: Table(PinballWeaponType, "Id"),
    pinball_world_config: Table(PinballWorldConfig, "Id"),
    popularity: Table(Popularity, "Id"),
    quest: Table(Quest, "Id"),
    regress_base: Table(RegressBase, "Id"),
    regress_bonus_reward: Table(RegressBonusReward, "Id"),
    regress_disposable_reward: Table(RegressDisposableReward, "Id"),
    regress_double_drop: Table(RegressDoubleDrop, "Id"),
    regress_entry: Table(RegressEntry, "Id"),
    regress_investigation: Table(RegressInvestigation, "Id"),
    regress_mark_time: Table(RegressMarkTime, "ActivityId"),
    regress_pay_gift: Table(RegressPayGift, "Id"),
    regress_quest: Table(RegressQuest, "Id"),
    regress_recommend: Table(RegressRecommend, "Id"),
    regress_rewards: Table(RegressRewards, "Id"),
    regress_sign_reward: Table(RegressSignReward, "Id"),
    regress_trial_role: Table(RegressTrialRole, "Id"),
    rhythm_activity: Table(RhythmActivity, "Id"),
    rhythm_bg: Table(RhythmBg, "Id"),
    rhythm_effect: Table(RhythmEffect, "Id"),
    rhythm_role: Table(RhythmRole, "Id"),
    rhythm_ship_action: Table(RhythmShipAction, "Id"),
    rhythm_ship_level: Table(RhythmShipLevel, "Id"),
    rhythm_ship_planet: Table(RhythmShipPlanet, "Id"),
    rhythm_sub_level: Table(RhythmSubLevel, "Id"),
    rhythm_task: Table(RhythmTask, "Id"),
    rhythm_task_tab: Table(RhythmTaskTab, "Id"),
    risk_harvest_activity_info: Table(RiskHarvestActivityInfo, "Id"),
    risk_harvest_artifact: Table(RiskHarvestArtifact, "Id"),
    risk_harvest_buff_group: Table(RiskHarvestBuffGroup, "Id"),
    risk_harvest_difficulty: Table(RiskHarvestDifficulty, "Id"),
    risk_harvest_inst: Table(RiskHarvestInst, "Id"),
    risk_harvest_score_reward: Table(RiskHarvestScoreReward, "Id"),
    role_develop_curve: Table(RoleDevelopCurve, "Id"),
    role_develop_type: Table(RoleDevelopType, "Id"),
    rover_rogue_activity: Table(RoverRogueActivity, "Id"),
    rover_rogue_bless: Table(RoverRogueBless, "Id"),
    rover_rogue_bless_group: Table(RoverRogueBlessGroup, "Id"),
    rover_rogue_bless_role: Table(RoverRogueBlessRole, "Id"),
    rover_rogue_currency: Table(RoverRogueCurrency, "Id"),
    rover_rogue_effect: Table(RoverRogueEffect, "Id"),
    rover_rogue_effect_group: Table(RoverRogueEffectGroup, "Id"),
    rover_rogue_effect_type: Table(RoverRogueEffectType, "Id"),
    rover_rogue_event_choice: Table(RoverRogueEventChoice, "Id"),
    rover_rogue_event_group: Table(RoverRogueEventGroup, "Id"),
    rover_rogue_goods: Table(RoverRogueGoods, "Id"),
    rover_rogue_increase_type: Table(RoverRogueIncreaseType, "Id"),
    rover_rogue_ins: Table(RoverRogueIns, "ActivityId"),
    rover_rogue_item: Table(RoverRogueItem, "Id"),
    rover_rogue_loot: Table(RoverRogueLoot, "Id"),
    rover_rogue_quality: Table(RoverRogueQuality, "Id"),
    rover_rogue_refresh: Table(RoverRogueRefresh, "Id"),
    rover_rogue_reward: Table(RoverRogueReward, "Id"),
    rover_rogue_road: Table(RoverRogueRoad, "Id"),
    rover_rogue_role: Table(RoverRogueRole, "Id"),
    rover_rogue_role_enhance: Table(RoverRogueRoleEnhance, "Id"),
    rover_rogue_role_type: Table(RoverRogueRoleType, "Id"),
    rover_rogue_room: Table(RoverRogueRoom, "Id"),
    rover_rogue_room_reward: Table(RoverRogueRoomReward, "Id"),
    rover_rogue_room_type: Table(RoverRogueRoomType, "Id"),
    rover_rogue_shop: Table(RoverRogueShop, "Id"),
    rover_rogue_talent_tree: Table(RoverRogueTalentTree, "Id"),
    score_reward: Table(ScoreReward, "Id"),
    sort: Table(Sort, "Id"),
    spring_festival: Table(SpringFestival, "Id"),
    spring_festival_area: Table(SpringFestivalArea, "Id"),
    spring_festival_area_camera: Table(SpringFestivalAreaCamera, "Id"),
    spring_festival_main_task: Table(SpringFestivalMainTask, "Id"),
    spring_festival_reward: Table(SpringFestivalReward, "Id"),
    spring_festival_reward_tab: Table(SpringFestivalRewardTab, "Id"),
    spring_festival_score_reward: Table(SpringFestivalScoreReward, "Id"),
    spring_festival_skip_entry: Table(SpringFestivalSkipEntry, "Id"),
    spring_festival_sub_task: Table(SpringFestivalSubTask, "Id"),
    spring_festival_unlock: Table(SpringFestivalUnlock, "Id"),
    state: Table(State, "StateId"),
    survivors_activity_config: Table(SurvivorsActivityConfig, "Id"),
    survivors_combo: Table(SurvivorsCombo, "Id"),
    survivors_deathrattle: Table(SurvivorsDeathrattle, "Id"),
    survivors_effect: Table(SurvivorsEffect, "Id"),
    survivors_golden_coin: Table(SurvivorsGoldenCoin, "Id"),
    survivors_item: Table(SurvivorsItem, "Id"),
    survivors_level: Table(SurvivorsLevel, "Id"),
    survivors_main_weight: Table(SurvivorsMainWeight, "Id"),
    survivors_monster_body: Table(SurvivorsMonsterBody, "Id"),
    survivors_monster_type: Table(SurvivorsMonsterType, "Id"),
    survivors_property: Table(SurvivorsProperty, "Id"),
    survivors_quality: Table(SurvivorsQuality, "Id"),
    survivors_role: Table(SurvivorsRole, "Id"),
    survivors_role_evolve: Table(SurvivorsRoleEvolve, "Id"),
    survivors_role_lv: Table(SurvivorsRoleLv, "Id"),
    survivors_score_reward: Table(SurvivorsScoreReward, "Id"),
    survivors_talent_effect: Table(SurvivorsTalentEffect, "Id"),
    survivors_talent_tree: Table(SurvivorsTalentTree, "Id"),
    survivors_task: Table(SurvivorsTask, "Id"),
    survivors_template: Table(SurvivorsTemplate, "Id"),
    survivors_wave: Table(SurvivorsWave, "Id"),
    survivors_weapon: Table(SurvivorsWeapon, "Id"),
    survivors_weapon_evolve: Table(SurvivorsWeaponEvolve, "Id"),
    survivors_weapon_lv: Table(SurvivorsWeaponLv, "Id"),
    take_weeds_difficulty: Table(TakeWeedsDifficulty, "Id"),
    tetris: Table(Tetris, "Id"),
    tetris_gem: Table(TetrisGem, "Id"),
    tetris_map: Table(TetrisMap, "Id"),
    tetris_preset: Table(TetrisPreset, "Id"),
    tetris_setting: Table(TetrisSetting, "Key"),
    tetris_shape: Table(TetrisShape, "Id"),
    tetris_shape_config: Table(TetrisShapeConfig, "Id"),
    tetris_style_config: Table(TetrisStyleConfig, "Id"),
    time_point_reward_config: Table(TimePointRewardConfig, "ActivityId"),
    total_top_up_reward: Table(TotalTopUpReward, "Id"),
    total_top_up_role_view_config: Table(TotalTopUpRoleViewConfig, "ItemId"),
    total_top_up_rotation: Table(TotalTopUpRotation, "Id"),
    total_top_up_score: Table(TotalTopUpScore, "Id"),
    total_top_up_view_config: Table(TotalTopUpViewConfig, "ActivityId"),
    track_moon_activity: Table(TrackMoonActivity, "Id"),
    track_moon_entrust: Table(TrackMoonEntrust, "Id"),
    track_moon_handbook_reward: Table(TrackMoonHandbookReward, "Id"),
    track_moon_memory: Table(TrackMoonMemory, "Id"),
    track_moon_target: Table(TrackMoonTarget, "Id"),
    track_moon_target_type: Table(TrackMoonTargetType, "Id"),
    train_role_dialog: Table(TrainRoleDialog, "Id"),
    trap_defense_activity: Table(TrapDefenseActivity, "Id"),
    trap_defense_attribute_show: Table(TrapDefenseAttributeShow, "Id"),
    trap_defense_auxiliary: Table(TrapDefenseAuxiliary, "Id"),
    trap_defense_auxiliary_type: Table(TrapDefenseAuxiliaryType, "Id"),
    trap_defense_base_config: Table(TrapDefenseBaseConfig, "ActivityId"),
    trap_defense_batch_config: Table(TrapDefenseBatchConfig, "Id"),
    trap_defense_bd: Table(TrapDefenseBd, "Id"),
    trap_defense_bd_buff: Table(TrapDefenseBdBuff, "Id"),
    trap_defense_bd_draw: Table(TrapDefenseBdDraw, "Id"),
    trap_defense_bd_group: Table(TrapDefenseBdGroup, "Id"),
    trap_defense_building: Table(TrapDefenseBuilding, "Id"),
    trap_defense_building_tab_type: Table(TrapDefenseBuildingTabType, "Id"),
    trap_defense_building_type: Table(TrapDefenseBuildingType, "Id"),
    trap_defense_csv_config: Table(TrapDefenseCsvConfig, "Id"),
    trap_defense_deathrattle: Table(TrapDefenseDeathrattle, "Id"),
    trap_defense_gaining: Table(TrapDefenseGaining, "Id"),
    trap_defense_golden_coin: Table(TrapDefenseGoldenCoin, "Id"),
    trap_defense_item: Table(TrapDefenseItem, "Id"),
    trap_defense_item_shop: Table(TrapDefenseItemShop, "Id"),
    trap_defense_map: Table(TrapDefenseMap, "MapId"),
    trap_defense_monster: Table(TrapDefenseMonster, "Id"),
    trap_defense_monster_body: Table(TrapDefenseMonsterBody, "Id"),
    trap_defense_monster_group_config: Table(TrapDefenseMonsterGroupConfig, "Id"),
    trap_defense_monster_risk: Table(TrapDefenseMonsterRisk, "Id"),
    trap_defense_monster_tag: Table(TrapDefenseMonsterTag, "Id"),
    trap_defense_monster_type: Table(TrapDefenseMonsterType, "Id"),
    trap_defense_reward: Table(TrapDefenseReward, "Id"),
    trap_defense_special_cell: Table(TrapDefenseSpecialCell, "Id"),
    trap_defense_special_cell_type: Table(TrapDefenseSpecialCellType, "Id"),
    trap_defense_special_reward: Table(TrapDefenseSpecialReward, "Id"),
    trap_defense_tech: Table(TrapDefenseTech, "Id"),
    trap_defense_wave: Table(TrapDefenseWave, "Id"),
    world_progress_curve: Table(WorldProgressCurve, "Id"),
    activity_quest_config: Table(ActivityQuestConfig, "Id"),
    activity_linkage: Table(ActivityLinkage, "Id"),
    skin_reward_activity_reward: Table(SkinRewardActivityReward, "Id"),
    preheat_sign_re: Table(PreheatSignRe, "Id"),
    fei_xue_preheat: Table(FeiXuePreheat, "Id"),
    world_new_journey: Table(WorldNewJourney, "Id"),
    adventure_task_chapter_v2: Table(AdventureTaskChapterV2, "Id"),
    adventure_task_v2: Table(AdventureTaskV2, "Id"),
    adventure_role: Table(AdventureRole, "RoleId"),
    newbie_carnival_param: Table(NewbieCarnivalParam, "ActivityId"),
    newbie_carnival_role: Table(NewbieCarnivalRole, "RoleId"),
    newbie_carnival_task_type: Table(NewbieCarnivalTaskType, "Id"),
    newbie_carnival_task: Table(NewbieCarnivalTask, "TaskId"),
    new_player_support_activiy: Table(NewPlayerSupportActiviy, "Id"),
    new_player_support_task: Table(NewPlayerSupportTask, "Id"),
    trial_role_info: Table(TrialRoleInfo, "Id"),
    new_player_support_activity_v2: Table(NewPlayerSupportActivityV2, "Id"),
    new_player_sup_v2_trial: Table(NewPlayerSupV2Trial, "Id"),
    coop_role: Table(CoopRole, "Id"),
    coop_role_level: Table(CoopRoleLevel, "Id"),
    coop_sp_reward: Table(CoopSpReward, "Id"),
    coop_task_config: Table(CoopTaskConfig, "Id"),
    gather_activity: Table(GatherActivity, "Id"),
    parkour_challenge: Table(ParkourChallenge, "Id"),
    life_point_activity: Table(LifePointActivity, "ActivityId"),
    life_point_entrance: Table(LifePointEntrance, "Id"),
    life_point_group: Table(LifePointGroup, "GroupId"),
    life_point_challenge: Table(LifePointChallenge, "Id"),
    fun_play_activity_challenge: Table(FunPlayActivityChallenge, "Id"),
    fun_play_sharp_comment: Table(FunPlaySharpComment, "CommentId"),
    team_par_k_our_cfg: Table(TeamParKOurCfg, "Id"),
    team_par_k_our_reward: Table(TeamParKOurReward, "Id"),
    kuji_activity: Table(KujiActivity, "ActivityId"),
    kuji_awards_group: Table(KujiAwardsGroup, "Id"),
    kuji_quest: Table(KujiQuest, "Id"),
    gu_qin_activity_param: Table(GuQinActivityParam, "Id"),
    gu_qin_activity_task: Table(GuQinActivityTask, "Id"),
    double_reward_activity: Table(DoubleRewardActivity, "Id"),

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
            .{ .ignore_unknown_fields = true, .allocate = .alloc_always },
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

fn isOptionalTable(comptime name: []const u8) bool {
    return std.mem.eql(u8, name, "condition") or
        std.mem.eql(u8, name, "condition_group") or
        std.mem.eql(u8, name, "explore_progress") or
        std.mem.eql(u8, name, "shop_info") or
        std.mem.eql(u8, name, "shop_fixed") or
        std.mem.eql(u8, name, "exchange_reward") or
        std.mem.eql(u8, name, "exchange_shared") or
        std.mem.eql(u8, name, "instance_enter_control") or
        std.mem.eql(u8, name, "instance_dungeon_entrance") or
        std.mem.eql(u8, name, "item_info") or
        std.mem.eql(u8, name, "reward_config") or
        std.mem.eql(u8, name, "level_play_data") or
        std.mem.eql(u8, name, "level_play_mapping") or
        std.mem.eql(u8, name, "photo_fight_activity") or
        std.mem.eql(u8, name, "photo_fight_activity_group") or
        std.mem.eql(u8, name, "photo_fight_reward") or
        std.mem.eql(u8, name, "babel_tower_activity") or
        std.mem.eql(u8, name, "item_exchange_limit") or
        std.mem.eql(u8, name, "babel_tower_level") or
        std.mem.eql(u8, name, "babel_tower_de_term") or
        std.mem.eql(u8, name, "babel_tower_de_term_mutex") or
        std.mem.eql(u8, name, "babel_tower_buff") or
        std.mem.eql(u8, name, "babel_tower_task") or
        std.mem.eql(u8, name, "babel_tower_daily_task") or
        std.mem.eql(u8, name, "babel_tower_difficulty") or
        std.mem.eql(u8, name, "babel_tower_quick") or
        std.mem.eql(u8, name, "slash_and_tower_cfg") or
        std.mem.eql(u8, name, "slash_and_tower_season") or
        std.mem.eql(u8, name, "monster_info") or
        std.mem.eql(u8, name, "slash_tower_stage_info") or
        std.mem.eql(u8, name, "quest_branch_config") or
        std.mem.eql(u8, name, "quest_branch_page_config") or
        std.mem.eql(u8, name, "quest_branch_component_group") or
        std.mem.eql(u8, name, "quest_time_point_config") or
        std.mem.eql(u8, name, "quest_tree_chapter") or
        std.mem.eql(u8, name, "quest_tree_node") or
        std.mem.eql(u8, name, "quest_tree_node_unlock") or
        std.mem.eql(u8, name, "quest_review_entry") or
        std.mem.eql(u8, name, "quest_review_tab") or
        std.mem.eql(u8, name, "quest_review_tree") or
        std.mem.eql(u8, name, "quest_review_line") or
        std.mem.eql(u8, name, "quest_review_node") or
        std.mem.eql(u8, name, "weather") or
        std.mem.eql(u8, name, "season_weather") or
        std.mem.eql(u8, name, "level_entity_config") or
        std.mem.eql(u8, name, "quest_data") or
        std.mem.eql(u8, name, "animal_handbook") or
        std.mem.eql(u8, name, "monster_handbook") or
        std.mem.eql(u8, name, "phantom_handbook") or
        std.mem.eql(u8, name, "geography_handbook") or
        std.mem.eql(u8, name, "item_handbook") or
        std.mem.eql(u8, name, "chip_handbook") or
        std.mem.eql(u8, name, "noun_handbook") or
        std.mem.eql(u8, name, "photograph_handbook") or
        std.mem.eql(u8, name, "plot_type") or
        std.mem.eql(u8, name, "realm_between_config") or
        std.mem.eql(u8, name, "realm_between_task") or
        std.mem.eql(u8, name, "realm_between_area") or
        std.mem.eql(u8, name, "realm_between_challenge") or
        std.mem.eql(u8, name, "realm_between_level_exp") or
        std.mem.eql(u8, name, "realm_between_phantom_gain") or
        std.mem.eql(u8, name, "road_book_config") or
        std.mem.eql(u8, name, "road_book_task") or
        std.mem.eql(u8, name, "road_book_area") or
        std.mem.eql(u8, name, "road_book_level_exp") or
        std.mem.eql(u8, name, "road_book_phantom_gain") or
        std.mem.eql(u8, name, "motorcycle_challenge") or
        std.mem.eql(u8, name, "map_travel_config") or
        std.mem.eql(u8, name, "travel_task") or
        std.mem.eql(u8, name, "travel_task_area") or
        std.mem.eql(u8, name, "travel_phantom_quest") or
        std.mem.eql(u8, name, "map_level_exp") or
        std.mem.eql(u8, name, "phantom_gain") or
        std.mem.eql(u8, name, "soar_challenge") or
        std.mem.eql(u8, name, "role_trial_activity") or
        std.mem.eql(u8, name, "role_trial_info") or
        std.mem.eql(u8, name, "role_skin_trial_activity") or
        std.mem.eql(u8, name, "role_skin_trial_info") or
        std.mem.eql(u8, name, "time_of_day") or
        std.mem.eql(u8, name, "moon_phase_reward") or
        std.mem.eql(u8, name, "phase_of_moon") or
        std.mem.eql(u8, name, "moon_label") or
        std.mem.eql(u8, name, "wuwu_task_package") or
        std.mem.eql(u8, name, "wuwu_week_task") or
        std.mem.eql(u8, name, "daily_adventure_activity") or
        std.mem.eql(u8, name, "daily_adventure_task") or
        std.mem.eql(u8, name, "daily_adventure_point") or
        std.mem.eql(u8, name, "match_three_level") or
        std.mem.eql(u8, name, "explore_activity_task") or
        std.mem.eql(u8, name, "turntable_info") or
        std.mem.eql(u8, name, "turntable_awards") or
        std.mem.eql(u8, name, "turntable_task") or
        std.mem.eql(u8, name, "spring_sign") or
        std.mem.eql(u8, name, "spring_reward") or
        std.mem.eql(u8, name, "settle_reward") or
        std.mem.eql(u8, name, "match_three_gameplay") or
        std.mem.eql(u8, name, "match_three_goal") or
        std.mem.eql(u8, name, "rogue_weekly_cycle") or
        std.mem.eql(u8, name, "rogue_season") or
        std.mem.eql(u8, name, "rogue_weekly_reward") or
        std.mem.eql(u8, name, "week_card") or
        std.mem.eql(u8, name, "week_card_content") or
        std.mem.eql(u8, name, "month_card_content") or
        std.mem.eql(u8, name, "scratch_card_activity") or
        std.mem.eql(u8, name, "scratch_card_round") or
        std.mem.eql(u8, name, "scratch_card_times") or
        std.mem.eql(u8, name, "scratch_card_reward") or
        std.mem.eql(u8, name, "time_point_reward_activity") or
        std.mem.eql(u8, name, "advertising_page_info") or
        std.mem.eql(u8, name, "role_gift_config") or
        std.mem.eql(u8, name, "track_moon_phase_activity") or
        std.mem.eql(u8, name, "linkage_reward") or
        std.mem.eql(u8, name, "newbie_course") or
        std.mem.eql(u8, name, "newbie_course_v2") or
        std.mem.eql(u8, name, "newbie_main_act_tab") or
        std.mem.eql(u8, name, "newbie_main_act_task") or
        std.mem.eql(u8, name, "newbie_main_act_reward") or
        std.mem.eql(u8, name, "tower_target") or
        std.mem.eql(u8, name, "tower_season_reward") or
        std.mem.eql(u8, name, "tower_quick_pass") or
        std.mem.eql(u8, name, "sheriff_question_csv") or
        std.mem.eql(u8, name, "activity_linkage") or
        std.mem.eql(u8, name, "skin_reward_activity_reward") or
        std.mem.eql(u8, name, "preheat_sign_re") or
        std.mem.eql(u8, name, "fei_xue_preheat") or
        std.mem.eql(u8, name, "world_new_journey") or
        std.mem.eql(u8, name, "adventure_task_chapter_v2") or
        std.mem.eql(u8, name, "adventure_task_v2") or
        std.mem.eql(u8, name, "adventure_role") or
        std.mem.eql(u8, name, "newbie_carnival_param") or
        std.mem.eql(u8, name, "newbie_carnival_role") or
        std.mem.eql(u8, name, "newbie_carnival_task_type") or
        std.mem.eql(u8, name, "newbie_carnival_task") or
        std.mem.eql(u8, name, "new_player_support_activiy") or
        std.mem.eql(u8, name, "new_player_support_task") or
        std.mem.eql(u8, name, "trial_role_info") or
        std.mem.eql(u8, name, "new_player_support_activity_v2") or
        std.mem.eql(u8, name, "new_player_sup_v2_trial") or
        std.mem.eql(u8, name, "coop_role") or
        std.mem.eql(u8, name, "coop_role_level") or
        std.mem.eql(u8, name, "coop_sp_reward") or
        std.mem.eql(u8, name, "coop_task_config") or
        std.mem.eql(u8, name, "gather_activity") or
        std.mem.eql(u8, name, "parkour_challenge") or
        std.mem.eql(u8, name, "life_point_activity") or
        std.mem.eql(u8, name, "life_point_entrance") or
        std.mem.eql(u8, name, "life_point_group") or
        std.mem.eql(u8, name, "life_point_challenge") or
        std.mem.eql(u8, name, "fun_play_activity_challenge") or
        std.mem.eql(u8, name, "fun_play_sharp_comment") or
        std.mem.eql(u8, name, "team_par_k_our_cfg") or
        std.mem.eql(u8, name, "team_par_k_our_reward") or
        std.mem.eql(u8, name, "kuji_activity") or
        std.mem.eql(u8, name, "kuji_awards_group") or
        std.mem.eql(u8, name, "kuji_quest") or
        std.mem.eql(u8, name, "gu_qin_activity_param") or
        std.mem.eql(u8, name, "gu_qin_activity_task") or
        std.mem.eql(u8, name, "double_reward_activity") or
        std.mem.eql(u8, name, "activity_quest_config") or
        std.mem.eql(u8, name, "abyss_activity") or
        std.mem.eql(u8, name, "abyss_cast_desc") or
        std.mem.eql(u8, name, "abyss_inst") or
        std.mem.eql(u8, name, "abyss_item") or
        std.mem.eql(u8, name, "abyss_little_role") or
        std.mem.eql(u8, name, "abyss_plugin_prop_desc") or
        std.mem.eql(u8, name, "abyss_quality") or
        std.mem.eql(u8, name, "abyss_reward") or
        std.mem.eql(u8, name, "abyss_reward_tab") or
        std.mem.eql(u8, name, "abyss_reward_type") or
        std.mem.eql(u8, name, "abyss_role_level") or
        std.mem.eql(u8, name, "abyss_role_slot") or
        std.mem.eql(u8, name, "abyss_room") or
        std.mem.eql(u8, name, "abyss_route") or
        std.mem.eql(u8, name, "abyss_settle") or
        std.mem.eql(u8, name, "abyss_synthesis") or
        std.mem.eql(u8, name, "anniversary_entrance") or
        std.mem.eql(u8, name, "avignon_stage") or
        std.mem.eql(u8, name, "avignon_task") or
        std.mem.eql(u8, name, "black_coast_theme_config") or
        std.mem.eql(u8, name, "black_coast_theme_reward_re") or
        std.mem.eql(u8, name, "black_coast_theme_stage_re") or
        std.mem.eql(u8, name, "black_coast_theme_task_re") or
        std.mem.eql(u8, name, "boss_piling_buff") or
        std.mem.eql(u8, name, "boss_piling_levels") or
        std.mem.eql(u8, name, "boss_piling_task") or
        std.mem.eql(u8, name, "boss_rush_activity") or
        std.mem.eql(u8, name, "boss_rush_buff") or
        std.mem.eql(u8, name, "boss_rush_buff_desc") or
        std.mem.eql(u8, name, "boss_rush_map_mark") or
        std.mem.eql(u8, name, "boss_rush_score") or
        std.mem.eql(u8, name, "boss_rush_task_config") or
        std.mem.eql(u8, name, "boss_rush_task_tab") or
        std.mem.eql(u8, name, "boss_rush_timer") or
        std.mem.eql(u8, name, "branch_line") or
        std.mem.eql(u8, name, "brochure") or
        std.mem.eql(u8, name, "buff_group") or
        std.mem.eql(u8, name, "building") or
        std.mem.eql(u8, name, "building_up_grade_curve") or
        std.mem.eql(u8, name, "character") or
        std.mem.eql(u8, name, "consumptive_activity") or
        std.mem.eql(u8, name, "consumptive_task") or
        std.mem.eql(u8, name, "consumptive_task_tab") or
        std.mem.eql(u8, name, "cornice_challenge") or
        std.mem.eql(u8, name, "cornice_quest") or
        std.mem.eql(u8, name, "daemon_hack_config_csv") or
        std.mem.eql(u8, name, "dango") or
        std.mem.eql(u8, name, "dango_brawl_activity") or
        std.mem.eql(u8, name, "dango_brawl_buff") or
        std.mem.eql(u8, name, "dango_brawl_challenge") or
        std.mem.eql(u8, name, "dango_brawl_damage_show") or
        std.mem.eql(u8, name, "dango_brawl_effect") or
        std.mem.eql(u8, name, "dango_brawl_item") or
        std.mem.eql(u8, name, "dango_brawl_item_compose") or
        std.mem.eql(u8, name, "dango_brawl_item_quality") or
        std.mem.eql(u8, name, "dango_brawl_item_sub_type") or
        std.mem.eql(u8, name, "dango_brawl_item_type") or
        std.mem.eql(u8, name, "dango_brawl_level") or
        std.mem.eql(u8, name, "dango_brawl_object_template") or
        std.mem.eql(u8, name, "dango_brawl_occupation") or
        std.mem.eql(u8, name, "dango_brawl_occupation_tag") or
        std.mem.eql(u8, name, "dango_brawl_opponent") or
        std.mem.eql(u8, name, "dango_brawl_passive_skill") or
        std.mem.eql(u8, name, "dango_brawl_pro_group") or
        std.mem.eql(u8, name, "dango_brawl_reward") or
        std.mem.eql(u8, name, "dango_brawl_reward_tab") or
        std.mem.eql(u8, name, "dango_brawl_role") or
        std.mem.eql(u8, name, "dango_brawl_round") or
        std.mem.eql(u8, name, "dango_brawl_score_reward") or
        std.mem.eql(u8, name, "dango_brawl_shop_evt") or
        std.mem.eql(u8, name, "dango_brawl_shop_refresh") or
        std.mem.eql(u8, name, "dango_brawl_skill") or
        std.mem.eql(u8, name, "dango_broadcast") or
        std.mem.eql(u8, name, "dango_monopoly") or
        std.mem.eql(u8, name, "dango_monopoly_board") or
        std.mem.eql(u8, name, "dango_monopoly_dice") or
        std.mem.eql(u8, name, "dango_monopoly_grid") or
        std.mem.eql(u8, name, "dango_monopoly_map_point") or
        std.mem.eql(u8, name, "dango_monopoly_property") or
        std.mem.eql(u8, name, "dango_monopoly_property_type") or
        std.mem.eql(u8, name, "dango_monopoly_task") or
        std.mem.eql(u8, name, "dango_skill") or
        std.mem.eql(u8, name, "dango_skill_effect") or
        std.mem.eql(u8, name, "dango_trash_talk") or
        std.mem.eql(u8, name, "direct_train_activity") or
        std.mem.eql(u8, name, "direct_train_highlight") or
        std.mem.eql(u8, name, "direct_train_main") or
        std.mem.eql(u8, name, "direct_train_pro") or
        std.mem.eql(u8, name, "drinks_batching") or
        std.mem.eql(u8, name, "drinks_dialog") or
        std.mem.eql(u8, name, "drinks_drink_base") or
        std.mem.eql(u8, name, "drinks_drink_mix") or
        std.mem.eql(u8, name, "drinks_flavor_range") or
        std.mem.eql(u8, name, "drinks_flavor_type") or
        std.mem.eql(u8, name, "drinks_ornament") or
        std.mem.eql(u8, name, "drinks_param") or
        std.mem.eql(u8, name, "drinks_require_list") or
        std.mem.eql(u8, name, "drinks_role_invite") or
        std.mem.eql(u8, name, "drinks_role_like_drink") or
        std.mem.eql(u8, name, "drinks_step_config") or
        std.mem.eql(u8, name, "drop_catch_drop_item") or
        std.mem.eql(u8, name, "drop_catch_drop_pool") or
        std.mem.eql(u8, name, "drop_catch_gameplay") or
        std.mem.eql(u8, name, "drop_catch_reward") or
        std.mem.eql(u8, name, "drop_catch_role") or
        std.mem.eql(u8, name, "drop_catch_role_book") or
        std.mem.eql(u8, name, "edge_runner") or
        std.mem.eql(u8, name, "edge_runner_lord_gym") or
        std.mem.eql(u8, name, "edge_runner_reward") or
        std.mem.eql(u8, name, "edge_runner_score_reward") or
        std.mem.eql(u8, name, "edge_runner_tag") or
        std.mem.eql(u8, name, "edge_runner_trial") or
        std.mem.eql(u8, name, "edge_runner_unlock") or
        std.mem.eql(u8, name, "encircle_challenge") or
        std.mem.eql(u8, name, "encircle_challenge_group") or
        std.mem.eql(u8, name, "encircle_map") or
        std.mem.eql(u8, name, "encircle_map_item") or
        std.mem.eql(u8, name, "entrust_finish_dialog") or
        std.mem.eql(u8, name, "entrust_role") or
        std.mem.eql(u8, name, "entrust_role_level") or
        std.mem.eql(u8, name, "entrust_type") or
        std.mem.eql(u8, name, "error_code") or
        std.mem.eql(u8, name, "evaluate") or
        std.mem.eql(u8, name, "farm_gold_activity") or
        std.mem.eql(u8, name, "farm_gold_difficulty") or
        std.mem.eql(u8, name, "farm_gold_map_mark") or
        std.mem.eql(u8, name, "farm_gold_recommend_tag") or
        std.mem.eql(u8, name, "farm_gold_score") or
        std.mem.eql(u8, name, "fishing_activity") or
        std.mem.eql(u8, name, "fishing_activity_group") or
        std.mem.eql(u8, name, "fishing_activity_limit_task") or
        std.mem.eql(u8, name, "fishing_activity_milestone") or
        std.mem.eql(u8, name, "fishing_cage") or
        std.mem.eql(u8, name, "fishing_delivery") or
        std.mem.eql(u8, name, "fishing_entrust") or
        std.mem.eql(u8, name, "fishing_entrust_pool") or
        std.mem.eql(u8, name, "fishing_entrust_type") or
        std.mem.eql(u8, name, "fishing_grid_item_shape") or
        std.mem.eql(u8, name, "fishing_illustrated_reward") or
        std.mem.eql(u8, name, "fishing_item") or
        std.mem.eql(u8, name, "fishing_manual_refresh") or
        std.mem.eql(u8, name, "fishing_notice") or
        std.mem.eql(u8, name, "fishing_npc_perform") or
        std.mem.eql(u8, name, "fishing_point") or
        std.mem.eql(u8, name, "fishing_port") or
        std.mem.eql(u8, name, "fishing_position") or
        std.mem.eql(u8, name, "fishing_qte_config") or
        std.mem.eql(u8, name, "fishing_quality") or
        std.mem.eql(u8, name, "fishing_reputation") or
        std.mem.eql(u8, name, "fishing_ship_skin") or
        std.mem.eql(u8, name, "fishing_tag") or
        std.mem.eql(u8, name, "fishing_tech") or
        std.mem.eql(u8, name, "fishing_tech_effect") or
        std.mem.eql(u8, name, "floro_ranch_action") or
        std.mem.eql(u8, name, "floro_ranch_action_type") or
        std.mem.eql(u8, name, "floro_ranch_activity") or
        std.mem.eql(u8, name, "floro_ranch_audio") or
        std.mem.eql(u8, name, "floro_ranch_buff") or
        std.mem.eql(u8, name, "floro_ranch_buff_type") or
        std.mem.eql(u8, name, "floro_ranch_card") or
        std.mem.eql(u8, name, "floro_ranch_card_group") or
        std.mem.eql(u8, name, "floro_ranch_card_weight") or
        std.mem.eql(u8, name, "floro_ranch_choice_type") or
        std.mem.eql(u8, name, "floro_ranch_currency") or
        std.mem.eql(u8, name, "floro_ranch_event") or
        std.mem.eql(u8, name, "floro_ranch_event_group") or
        std.mem.eql(u8, name, "floro_ranch_filter_type") or
        std.mem.eql(u8, name, "floro_ranch_ins") or
        std.mem.eql(u8, name, "floro_ranch_race") or
        std.mem.eql(u8, name, "floro_ranch_rarity") or
        std.mem.eql(u8, name, "floro_ranch_refresh") or
        std.mem.eql(u8, name, "floro_ranch_reward") or
        std.mem.eql(u8, name, "floro_ranch_skill") or
        std.mem.eql(u8, name, "floro_ranch_skill_type") or
        std.mem.eql(u8, name, "floro_ranch_sub_choice") or
        std.mem.eql(u8, name, "floro_ranch_sub_ins") or
        std.mem.eql(u8, name, "floro_ranch_tag") or
        std.mem.eql(u8, name, "floro_ranch_task") or
        std.mem.eql(u8, name, "floro_ranch_task_tab") or
        std.mem.eql(u8, name, "floro_ranch_tech") or
        std.mem.eql(u8, name, "floro_ranch_tech_effect") or
        std.mem.eql(u8, name, "floro_ranch_terrain") or
        std.mem.eql(u8, name, "floro_ranch_toy") or
        std.mem.eql(u8, name, "floro_ranch_toy_weight") or
        std.mem.eql(u8, name, "floro_ranch_unit_type") or
        std.mem.eql(u8, name, "floro_ranch_weekl_event_group") or
        std.mem.eql(u8, name, "floro_ranch_weekly_choice") or
        std.mem.eql(u8, name, "floro_ranch_weekly_event") or
        std.mem.eql(u8, name, "furniture") or
        std.mem.eql(u8, name, "furniture_diy_tag") or
        std.mem.eql(u8, name, "furniture_filter_config") or
        std.mem.eql(u8, name, "furniture_preset_config") or
        std.mem.eql(u8, name, "furniture_quality_config") or
        std.mem.eql(u8, name, "giant_animation_register") or
        std.mem.eql(u8, name, "giant_delivery_reward") or
        std.mem.eql(u8, name, "giant_item") or
        std.mem.eql(u8, name, "giant_item_access") or
        std.mem.eql(u8, name, "giant_level_unlock") or
        std.mem.eql(u8, name, "giant_response") or
        std.mem.eql(u8, name, "giant_total_progress") or
        std.mem.eql(u8, name, "golem_crack") or
        std.mem.eql(u8, name, "guess_joker_ai_plot_config") or
        std.mem.eql(u8, name, "guess_joker_ai_config") or
        std.mem.eql(u8, name, "guess_joker_level") or
        std.mem.eql(u8, name, "guess_joker_param") or
        std.mem.eql(u8, name, "guess_joker_plot_config") or
        std.mem.eql(u8, name, "joker_deck") or
        std.mem.eql(u8, name, "joker_skill") or
        std.mem.eql(u8, name, "joker_skill_triggle") or
        std.mem.eql(u8, name, "kill_monsters_scores") or
        std.mem.eql(u8, name, "kurotato_activity_config") or
        std.mem.eql(u8, name, "kurotato_build") or
        std.mem.eql(u8, name, "kurotato_character") or
        std.mem.eql(u8, name, "kurotato_character_upgrade") or
        std.mem.eql(u8, name, "kurotato_deathrattle") or
        std.mem.eql(u8, name, "kurotato_draw") or
        std.mem.eql(u8, name, "kurotato_drop") or
        std.mem.eql(u8, name, "kurotato_effect") or
        std.mem.eql(u8, name, "kurotato_exp") or
        std.mem.eql(u8, name, "kurotato_formula") or
        std.mem.eql(u8, name, "kurotato_general_growth") or
        std.mem.eql(u8, name, "kurotato_handbook") or
        std.mem.eql(u8, name, "kurotato_item") or
        std.mem.eql(u8, name, "kurotato_level") or
        std.mem.eql(u8, name, "kurotato_level_character") or
        std.mem.eql(u8, name, "kurotato_level_group") or
        std.mem.eql(u8, name, "kurotato_level_growth") or
        std.mem.eql(u8, name, "kurotato_level_second_group") or
        std.mem.eql(u8, name, "kurotato_limit_award") or
        std.mem.eql(u8, name, "kurotato_monster") or
        std.mem.eql(u8, name, "kurotato_monster_attribute") or
        std.mem.eql(u8, name, "kurotato_monster_body") or
        std.mem.eql(u8, name, "kurotato_monster_risk") or
        std.mem.eql(u8, name, "kurotato_monster_tag") or
        std.mem.eql(u8, name, "kurotato_monster_type") or
        std.mem.eql(u8, name, "kurotato_property") or
        std.mem.eql(u8, name, "kurotato_quality") or
        std.mem.eql(u8, name, "kurotato_res_award") or
        std.mem.eql(u8, name, "kurotato_reward_tab") or
        std.mem.eql(u8, name, "kurotato_score_award") or
        std.mem.eql(u8, name, "kurotato_spawn") or
        std.mem.eql(u8, name, "kurotato_structure") or
        std.mem.eql(u8, name, "kurotato_tag") or
        std.mem.eql(u8, name, "kurotato_wave") or
        std.mem.eql(u8, name, "kurotato_wave_level") or
        std.mem.eql(u8, name, "kurotato_waypoints") or
        std.mem.eql(u8, name, "kurotato_weapon") or
        std.mem.eql(u8, name, "kurotato_weapon_build") or
        std.mem.eql(u8, name, "kurotato_weapon_group") or
        std.mem.eql(u8, name, "line_cross_activity") or
        std.mem.eql(u8, name, "line_cross_challenge") or
        std.mem.eql(u8, name, "line_cross_entrance") or
        std.mem.eql(u8, name, "line_cross_group") or
        std.mem.eql(u8, name, "long_shan_activity_config") or
        std.mem.eql(u8, name, "long_shan_score_reward") or
        std.mem.eql(u8, name, "long_shan_stage") or
        std.mem.eql(u8, name, "long_shan_task") or
        std.mem.eql(u8, name, "long_shan_ui_config") or
        std.mem.eql(u8, name, "main_line") or
        std.mem.eql(u8, name, "motor_decal_preview") or
        std.mem.eql(u8, name, "motor_decal_quest") or
        std.mem.eql(u8, name, "motor_develop_activity") or
        std.mem.eql(u8, name, "motor_develop_task") or
        std.mem.eql(u8, name, "motor_fight_activity") or
        std.mem.eql(u8, name, "motor_fight_attr") or
        std.mem.eql(u8, name, "motor_fight_attr_show") or
        std.mem.eql(u8, name, "motor_fight_boss_drop") or
        std.mem.eql(u8, name, "motor_fight_boss_refresh") or
        std.mem.eql(u8, name, "motor_fight_buff_effect") or
        std.mem.eql(u8, name, "motor_fight_buff_gate") or
        std.mem.eql(u8, name, "motor_fight_buff_gate_refresh") or
        std.mem.eql(u8, name, "motor_fight_collection") or
        std.mem.eql(u8, name, "motor_fight_condition") or
        std.mem.eql(u8, name, "motor_fight_item") or
        std.mem.eql(u8, name, "motor_fight_item_type") or
        std.mem.eql(u8, name, "motor_fight_level") or
        std.mem.eql(u8, name, "motor_fight_level_type") or
        std.mem.eql(u8, name, "motor_fight_main_level") or
        std.mem.eql(u8, name, "motor_fight_monster_drop") or
        std.mem.eql(u8, name, "motor_fight_monster_refresh") or
        std.mem.eql(u8, name, "motor_fight_quality") or
        std.mem.eql(u8, name, "motor_fight_rank") or
        std.mem.eql(u8, name, "motor_fight_role") or
        std.mem.eql(u8, name, "motor_fight_sub_level") or
        std.mem.eql(u8, name, "motor_fight_talent") or
        std.mem.eql(u8, name, "motor_fight_task") or
        std.mem.eql(u8, name, "motor_fight_task_tab") or
        std.mem.eql(u8, name, "motor_fight_wave") or
        std.mem.eql(u8, name, "motor_fight_wave_group") or
        std.mem.eql(u8, name, "motor_linkage_quest") or
        std.mem.eql(u8, name, "motor_online_buff") or
        std.mem.eql(u8, name, "motor_online_role_skin") or
        std.mem.eql(u8, name, "motor_parkour") or
        std.mem.eql(u8, name, "motor_parkour_npc") or
        std.mem.eql(u8, name, "motor_parkour_rank") or
        std.mem.eql(u8, name, "motor_parkour_record") or
        std.mem.eql(u8, name, "motor_parkour_reward") or
        std.mem.eql(u8, name, "mow_tower_buff_re") or
        std.mem.eql(u8, name, "mow_tower_levels_re") or
        std.mem.eql(u8, name, "mow_tower_reward_re") or
        std.mem.eql(u8, name, "new_tower_boss_buff") or
        std.mem.eql(u8, name, "new_tower_buff") or
        std.mem.eql(u8, name, "new_tower_level") or
        std.mem.eql(u8, name, "new_tower_medal") or
        std.mem.eql(u8, name, "new_tower_param") or
        std.mem.eql(u8, name, "new_tower_role") or
        std.mem.eql(u8, name, "new_tower_score_level") or
        std.mem.eql(u8, name, "new_tower_score_reward") or
        std.mem.eql(u8, name, "new_tower_season") or
        std.mem.eql(u8, name, "new_tower_season_award") or
        std.mem.eql(u8, name, "new_tower_season_s_award") or
        std.mem.eql(u8, name, "new_tower_tag") or
        std.mem.eql(u8, name, "new_tower_team_feature") or
        std.mem.eql(u8, name, "new_tower_wave") or
        std.mem.eql(u8, name, "online_motor_broadcast") or
        std.mem.eql(u8, name, "online_motor_global_task") or
        std.mem.eql(u8, name, "online_motor_level") or
        std.mem.eql(u8, name, "online_motor_level_task") or
        std.mem.eql(u8, name, "person_progress_curve") or
        std.mem.eql(u8, name, "phantom_battle_activity") or
        std.mem.eql(u8, name, "phantom_battle_badge") or
        std.mem.eql(u8, name, "phantom_battle_badge_group") or
        std.mem.eql(u8, name, "phantom_battle_badge_reward") or
        std.mem.eql(u8, name, "phantom_battle_buff") or
        std.mem.eql(u8, name, "phantom_battle_card") or
        std.mem.eql(u8, name, "phantom_battle_card_effect") or
        std.mem.eql(u8, name, "phantom_battle_card_element") or
        std.mem.eql(u8, name, "phantom_battle_card_filter") or
        std.mem.eql(u8, name, "phantom_battle_card_group") or
        std.mem.eql(u8, name, "phantom_battle_card_group_info") or
        std.mem.eql(u8, name, "phantom_battle_card_reward") or
        std.mem.eql(u8, name, "phantom_battle_card_role") or
        std.mem.eql(u8, name, "phantom_battle_card_slot_sort") or
        std.mem.eql(u8, name, "phantom_battle_challenge") or
        std.mem.eql(u8, name, "phantom_battle_condition") or
        std.mem.eql(u8, name, "phantom_battle_condition_group") or
        std.mem.eql(u8, name, "phantom_battle_count") or
        std.mem.eql(u8, name, "phantom_battle_count_type") or
        std.mem.eql(u8, name, "phantom_battle_dialog") or
        std.mem.eql(u8, name, "phantom_battle_entry") or
        std.mem.eql(u8, name, "phantom_battle_factor") or
        std.mem.eql(u8, name, "phantom_battle_four_c_task") or
        std.mem.eql(u8, name, "phantom_battle_guide") or
        std.mem.eql(u8, name, "phantom_battle_gym") or
        std.mem.eql(u8, name, "phantom_battle_integration_lv") or
        std.mem.eql(u8, name, "phantom_battle_map_param") or
        std.mem.eql(u8, name, "phantom_battle_master_level") or
        std.mem.eql(u8, name, "phantom_battle_master_title") or
        std.mem.eql(u8, name, "phantom_battle_npc") or
        std.mem.eql(u8, name, "phantom_battle_record") or
        std.mem.eql(u8, name, "phantom_battle_record_group") or
        std.mem.eql(u8, name, "phantom_battle_skill") or
        std.mem.eql(u8, name, "phantom_battle_task") or
        std.mem.eql(u8, name, "phantom_battle_task_tab") or
        std.mem.eql(u8, name, "phantom_battle_week_exp") or
        std.mem.eql(u8, name, "phantom_battle_win_seq") or
        std.mem.eql(u8, name, "pinball_activity") or
        std.mem.eql(u8, name, "pinball_attr") or
        std.mem.eql(u8, name, "pinball_avg_style_config") or
        std.mem.eql(u8, name, "pinball_bd_config") or
        std.mem.eql(u8, name, "pinball_buff_config") or
        std.mem.eql(u8, name, "pinball_chapter_config") or
        std.mem.eql(u8, name, "pinball_class_config") or
        std.mem.eql(u8, name, "pinball_common_item") or
        std.mem.eql(u8, name, "pinball_creature") or
        std.mem.eql(u8, name, "pinball_daily_config") or
        std.mem.eql(u8, name, "pinball_damage") or
        std.mem.eql(u8, name, "pinball_deathrattle") or
        std.mem.eql(u8, name, "pinball_effect") or
        std.mem.eql(u8, name, "pinball_entity_test") or
        std.mem.eql(u8, name, "pinball_level_config") or
        std.mem.eql(u8, name, "pinball_level_target") or
        std.mem.eql(u8, name, "pinball_monster") or
        std.mem.eql(u8, name, "pinball_monster_attr") or
        std.mem.eql(u8, name, "pinball_monster_risk_type") or
        std.mem.eql(u8, name, "pinball_monster_skill_display") or
        std.mem.eql(u8, name, "pinball_monster_type") or
        std.mem.eql(u8, name, "pinball_property_index") or
        std.mem.eql(u8, name, "pinball_rank") or
        std.mem.eql(u8, name, "pinball_role_config") or
        std.mem.eql(u8, name, "pinball_role_level_config") or
        std.mem.eql(u8, name, "pinball_skill_display_config") or
        std.mem.eql(u8, name, "pinball_spawn_config") or
        std.mem.eql(u8, name, "pinball_task") or
        std.mem.eql(u8, name, "pinball_wave_config") or
        std.mem.eql(u8, name, "pinball_weapon_attr") or
        std.mem.eql(u8, name, "pinball_weapon_config") or
        std.mem.eql(u8, name, "pinball_weapon_main_entry") or
        std.mem.eql(u8, name, "pinball_weapon_quality") or
        std.mem.eql(u8, name, "pinball_weapon_sub_entry") or
        std.mem.eql(u8, name, "pinball_weapon_type") or
        std.mem.eql(u8, name, "pinball_world_config") or
        std.mem.eql(u8, name, "popularity") or
        std.mem.eql(u8, name, "quest") or
        std.mem.eql(u8, name, "regress_base") or
        std.mem.eql(u8, name, "regress_bonus_reward") or
        std.mem.eql(u8, name, "regress_disposable_reward") or
        std.mem.eql(u8, name, "regress_double_drop") or
        std.mem.eql(u8, name, "regress_entry") or
        std.mem.eql(u8, name, "regress_investigation") or
        std.mem.eql(u8, name, "regress_mark_time") or
        std.mem.eql(u8, name, "regress_pay_gift") or
        std.mem.eql(u8, name, "regress_quest") or
        std.mem.eql(u8, name, "regress_recommend") or
        std.mem.eql(u8, name, "regress_rewards") or
        std.mem.eql(u8, name, "regress_sign_reward") or
        std.mem.eql(u8, name, "regress_trial_role") or
        std.mem.eql(u8, name, "rhythm_activity") or
        std.mem.eql(u8, name, "rhythm_bg") or
        std.mem.eql(u8, name, "rhythm_effect") or
        std.mem.eql(u8, name, "rhythm_role") or
        std.mem.eql(u8, name, "rhythm_ship_action") or
        std.mem.eql(u8, name, "rhythm_ship_level") or
        std.mem.eql(u8, name, "rhythm_ship_planet") or
        std.mem.eql(u8, name, "rhythm_sub_level") or
        std.mem.eql(u8, name, "rhythm_task") or
        std.mem.eql(u8, name, "rhythm_task_tab") or
        std.mem.eql(u8, name, "risk_harvest_activity_info") or
        std.mem.eql(u8, name, "risk_harvest_artifact") or
        std.mem.eql(u8, name, "risk_harvest_buff_group") or
        std.mem.eql(u8, name, "risk_harvest_difficulty") or
        std.mem.eql(u8, name, "risk_harvest_inst") or
        std.mem.eql(u8, name, "risk_harvest_score_reward") or
        std.mem.eql(u8, name, "role_develop_curve") or
        std.mem.eql(u8, name, "role_develop_type") or
        std.mem.eql(u8, name, "rover_rogue_activity") or
        std.mem.eql(u8, name, "rover_rogue_bless") or
        std.mem.eql(u8, name, "rover_rogue_bless_group") or
        std.mem.eql(u8, name, "rover_rogue_bless_role") or
        std.mem.eql(u8, name, "rover_rogue_currency") or
        std.mem.eql(u8, name, "rover_rogue_effect") or
        std.mem.eql(u8, name, "rover_rogue_effect_group") or
        std.mem.eql(u8, name, "rover_rogue_effect_type") or
        std.mem.eql(u8, name, "rover_rogue_event_choice") or
        std.mem.eql(u8, name, "rover_rogue_event_group") or
        std.mem.eql(u8, name, "rover_rogue_goods") or
        std.mem.eql(u8, name, "rover_rogue_increase_type") or
        std.mem.eql(u8, name, "rover_rogue_ins") or
        std.mem.eql(u8, name, "rover_rogue_item") or
        std.mem.eql(u8, name, "rover_rogue_loot") or
        std.mem.eql(u8, name, "rover_rogue_quality") or
        std.mem.eql(u8, name, "rover_rogue_refresh") or
        std.mem.eql(u8, name, "rover_rogue_reward") or
        std.mem.eql(u8, name, "rover_rogue_road") or
        std.mem.eql(u8, name, "rover_rogue_role") or
        std.mem.eql(u8, name, "rover_rogue_role_enhance") or
        std.mem.eql(u8, name, "rover_rogue_role_type") or
        std.mem.eql(u8, name, "rover_rogue_room") or
        std.mem.eql(u8, name, "rover_rogue_room_reward") or
        std.mem.eql(u8, name, "rover_rogue_room_type") or
        std.mem.eql(u8, name, "rover_rogue_shop") or
        std.mem.eql(u8, name, "rover_rogue_talent_tree") or
        std.mem.eql(u8, name, "score_reward") or
        std.mem.eql(u8, name, "sort") or
        std.mem.eql(u8, name, "spring_festival") or
        std.mem.eql(u8, name, "spring_festival_area") or
        std.mem.eql(u8, name, "spring_festival_area_camera") or
        std.mem.eql(u8, name, "spring_festival_main_task") or
        std.mem.eql(u8, name, "spring_festival_reward") or
        std.mem.eql(u8, name, "spring_festival_reward_tab") or
        std.mem.eql(u8, name, "spring_festival_score_reward") or
        std.mem.eql(u8, name, "spring_festival_skip_entry") or
        std.mem.eql(u8, name, "spring_festival_sub_task") or
        std.mem.eql(u8, name, "spring_festival_unlock") or
        std.mem.eql(u8, name, "state") or
        std.mem.eql(u8, name, "survivors_activity_config") or
        std.mem.eql(u8, name, "survivors_combo") or
        std.mem.eql(u8, name, "survivors_deathrattle") or
        std.mem.eql(u8, name, "survivors_effect") or
        std.mem.eql(u8, name, "survivors_golden_coin") or
        std.mem.eql(u8, name, "survivors_item") or
        std.mem.eql(u8, name, "survivors_level") or
        std.mem.eql(u8, name, "survivors_main_weight") or
        std.mem.eql(u8, name, "survivors_monster_body") or
        std.mem.eql(u8, name, "survivors_monster_type") or
        std.mem.eql(u8, name, "survivors_property") or
        std.mem.eql(u8, name, "survivors_quality") or
        std.mem.eql(u8, name, "survivors_role") or
        std.mem.eql(u8, name, "survivors_role_evolve") or
        std.mem.eql(u8, name, "survivors_role_lv") or
        std.mem.eql(u8, name, "survivors_score_reward") or
        std.mem.eql(u8, name, "survivors_talent_effect") or
        std.mem.eql(u8, name, "survivors_talent_tree") or
        std.mem.eql(u8, name, "survivors_task") or
        std.mem.eql(u8, name, "survivors_template") or
        std.mem.eql(u8, name, "survivors_wave") or
        std.mem.eql(u8, name, "survivors_weapon") or
        std.mem.eql(u8, name, "survivors_weapon_evolve") or
        std.mem.eql(u8, name, "survivors_weapon_lv") or
        std.mem.eql(u8, name, "take_weeds_difficulty") or
        std.mem.eql(u8, name, "tetris") or
        std.mem.eql(u8, name, "tetris_gem") or
        std.mem.eql(u8, name, "tetris_map") or
        std.mem.eql(u8, name, "tetris_preset") or
        std.mem.eql(u8, name, "tetris_setting") or
        std.mem.eql(u8, name, "tetris_shape") or
        std.mem.eql(u8, name, "tetris_shape_config") or
        std.mem.eql(u8, name, "tetris_style_config") or
        std.mem.eql(u8, name, "time_point_reward_config") or
        std.mem.eql(u8, name, "total_top_up_reward") or
        std.mem.eql(u8, name, "total_top_up_role_view_config") or
        std.mem.eql(u8, name, "total_top_up_rotation") or
        std.mem.eql(u8, name, "total_top_up_score") or
        std.mem.eql(u8, name, "total_top_up_view_config") or
        std.mem.eql(u8, name, "track_moon_activity") or
        std.mem.eql(u8, name, "track_moon_entrust") or
        std.mem.eql(u8, name, "track_moon_handbook_reward") or
        std.mem.eql(u8, name, "track_moon_memory") or
        std.mem.eql(u8, name, "track_moon_target") or
        std.mem.eql(u8, name, "track_moon_target_type") or
        std.mem.eql(u8, name, "train_role_dialog") or
        std.mem.eql(u8, name, "trap_defense_activity") or
        std.mem.eql(u8, name, "trap_defense_attribute_show") or
        std.mem.eql(u8, name, "trap_defense_auxiliary") or
        std.mem.eql(u8, name, "trap_defense_auxiliary_type") or
        std.mem.eql(u8, name, "trap_defense_base_config") or
        std.mem.eql(u8, name, "trap_defense_batch_config") or
        std.mem.eql(u8, name, "trap_defense_bd") or
        std.mem.eql(u8, name, "trap_defense_bd_buff") or
        std.mem.eql(u8, name, "trap_defense_bd_draw") or
        std.mem.eql(u8, name, "trap_defense_bd_group") or
        std.mem.eql(u8, name, "trap_defense_building") or
        std.mem.eql(u8, name, "trap_defense_building_tab_type") or
        std.mem.eql(u8, name, "trap_defense_building_type") or
        std.mem.eql(u8, name, "trap_defense_csv_config") or
        std.mem.eql(u8, name, "trap_defense_deathrattle") or
        std.mem.eql(u8, name, "trap_defense_gaining") or
        std.mem.eql(u8, name, "trap_defense_golden_coin") or
        std.mem.eql(u8, name, "trap_defense_item") or
        std.mem.eql(u8, name, "trap_defense_item_shop") or
        std.mem.eql(u8, name, "trap_defense_map") or
        std.mem.eql(u8, name, "trap_defense_monster") or
        std.mem.eql(u8, name, "trap_defense_monster_body") or
        std.mem.eql(u8, name, "trap_defense_monster_group_config") or
        std.mem.eql(u8, name, "trap_defense_monster_risk") or
        std.mem.eql(u8, name, "trap_defense_monster_tag") or
        std.mem.eql(u8, name, "trap_defense_monster_type") or
        std.mem.eql(u8, name, "trap_defense_reward") or
        std.mem.eql(u8, name, "trap_defense_special_cell") or
        std.mem.eql(u8, name, "trap_defense_special_cell_type") or
        std.mem.eql(u8, name, "trap_defense_special_reward") or
        std.mem.eql(u8, name, "trap_defense_tech") or
        std.mem.eql(u8, name, "trap_defense_wave") or
        std.mem.eql(u8, name, "world_progress_curve") or
        std.mem.eql(u8, name, "role_tower_branch") or
        std.mem.eql(u8, name, "role_tower_buff") or
        std.mem.eql(u8, name, "role_tower_cond") or
        std.mem.eql(u8, name, "role_tower_echo_level") or
        std.mem.eql(u8, name, "role_tower_floor") or
        std.mem.eql(u8, name, "role_tower_level") or
        std.mem.eql(u8, name, "role_tower_level_group") or
        std.mem.eql(u8, name, "role_tower_param") or
        std.mem.eql(u8, name, "role_tower_reward") or
        std.mem.eql(u8, name, "role_tower_reward_tab") or
        std.mem.eql(u8, name, "role_tower_role") or
        std.mem.eql(u8, name, "role_tower_score_reward") or
        std.mem.eql(u8, name, "role_tower_stage") or
        std.mem.eql(u8, name, "role_tower_star") or
        std.mem.eql(u8, name, "role_tower_star_group") or
        std.mem.eql(u8, name, "role_tower_token") or
        std.mem.eql(u8, name, "role_tower_token_type") or
        std.mem.eql(u8, name, "role_tower_token_zone") or
        std.mem.eql(u8, name, "role_tower_wave") or
        std.mem.eql(u8, name, "tower_guide") or
        std.mem.eql(u8, name, "artemis") or
        std.mem.eql(u8, name, "ciaccona_activity_config") or
        std.mem.eql(u8, name, "ciaccona_activity_reward") or
        std.mem.eql(u8, name, "ciaccona_gal_chapter") or
        std.mem.eql(u8, name, "ciaccona_gal_choice") or
        std.mem.eql(u8, name, "ciaccona_gal_sub_ending") or
        std.mem.eql(u8, name, "ciaccona_gal_ending") or
        std.mem.eql(u8, name, "ciaccona_chapter_slot") or
        std.mem.eql(u8, name, "ciaccona_gal_step") or
        std.mem.eql(u8, name, "rogue_white_cat") or
        std.mem.eql(u8, name, "rogue_white_cat_inst") or
        std.mem.eql(u8, name, "rogue_white_cat_reward") or
        std.mem.eql(u8, name, "rogue_white_cat_boss_reward") or
        std.mem.eql(u8, name, "racing_bets_season") or
        std.mem.eql(u8, name, "racing_bets_match") or
        std.mem.eql(u8, name, "racing_bets_group_match") or
        std.mem.eql(u8, name, "racing_bets_leg_matches") or
        std.mem.eql(u8, name, "racing_bets_reward") or
        std.mem.eql(u8, name, "infr_activity_task") or
        std.mem.eql(u8, name, "infr_v2_level") or
        std.mem.eql(u8, name, "infr_v2_reward") or
        std.mem.eql(u8, name, "infr_v2_score_reward") or
        std.mem.eql(u8, name, "infr_archive_task") or
        std.mem.eql(u8, name, "infr_phone_task") or
        std.mem.eql(u8, name, "tower_defence_instance") or
        std.mem.eql(u8, name, "tower_defence_reward") or
        std.mem.eql(u8, name, "tower_defence_map_mark") or
        std.mem.eql(u8, name, "flag_challenge_activity") or
        std.mem.eql(u8, name, "flag_challenge_area") or
        std.mem.eql(u8, name, "flag_challenge_level") or
        std.mem.eql(u8, name, "flag_challenge_task") or
        std.mem.eql(u8, name, "flag_challenge_role_level") or
        std.mem.eql(u8, name, "morale_area") or
        std.mem.eql(u8, name, "morale_play") or
        std.mem.eql(u8, name, "morale_flag_type") or
        std.mem.eql(u8, name, "morale_keep_level") or
        std.mem.eql(u8, name, "morale_level") or
        std.mem.eql(u8, name, "flag_stronghold") or
        std.mem.eql(u8, name, "rogue_res_end_award") or
        std.mem.eql(u8, name, "rogue_res_collection") or
        std.mem.eql(u8, name, "circum_fluence_task") or
        std.mem.eql(u8, name, "solar_school_task") or
        std.mem.eql(u8, name, "sheriff_question_main_csv");
}

pub fn load(gpa: Allocator, io: Io) !DataTables {
    @setEvalBranchQuota(500000);
    var tables: DataTables = undefined;

    tables.arena = ArenaAllocator.init(gpa);
    errdefer tables.arena.deinit();

    inline for (std.meta.fields(DataTables)) |field| {
        if (field.type == ArenaAllocator or field.type == CommonParam) continue;

        var table: field.type = .init;
        const base_path = "assets/BinData/" ++ field.type.json;

        const items: @FieldType(field.type, "items") = if (comptime isOptionalTable(field.name))
            loadTableItems(
                @FieldType(field.type, "items"),
                gpa,
                &tables.arena,
                io,
                base_path,
            ) catch |err| switch (err) {
                error.FileNotFound => &.{},
                else => return err,
            }
        else
            try loadTableItems(
                @FieldType(field.type, "items"),
                gpa,
                &tables.arena,
                io,
                base_path,
            );
        table.items = items;

        for (table.items, 0..) |item, index| {
            const key = @field(item, field.type.key);
            try table.index.put(tables.arena.allocator(), key, index);
        }

        @field(tables, field.name) = table;
    }

    tables.common_params = try loadCommonParams(gpa, &tables.arena, io);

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
    const reson_conf = tables.getWeaponReson((tables.weapon_conf.getDataById(weapon.id) orelse unreachable).ResonId, weapon.reson_level) orelse unreachable;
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
