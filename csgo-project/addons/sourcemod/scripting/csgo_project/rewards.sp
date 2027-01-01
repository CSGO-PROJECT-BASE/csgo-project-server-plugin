/**
 * =============================================================================
 * CS:GO Project — rewards.sp
 *
 * End-of-match reward drops + ELO announcement support, integrated with the
 * CS:GO Project launcher/coordinator stack:
 *
 *  - 23 Dec 2026: THE HOST works out what drops, counts the daily limit and
 *    gives the items (launcher: src/match_drops.cpp). This server only reports
 *    who earned drops (rewards_send.sp) and shows the answer. What can drop is
 *    in launcher\host_data\match_drops, and the amounts and odds are the
 *    host's perks settings. No account of ours is kept on a game server.
 *  - NAMES (5 Oct 2026): players now see "Supporter" and "Supporter+". They
 *    used to be called Donator and Supporter. The code, the cvars, the cfg
 *    file names and the website still use the OLD words underneath, so in
 *    this file ROLE_DONATOR / "donator" means Supporter, and ROLE_SUPPORTER /
 *    "supporter" means Supporter+. Only what players read was changed.
 *  - The role comes from the website (the internal DB API's GET /game/player,
 *    csgop_drops_api_url + csgop_drops_api_token), looked up when a player
 *    connects. donators.cfg / supporters.cfg still work as hand-made grants.
 * =============================================================================
 */

#define DONATORS_FILE "configs/csgo_project/donators.cfg"
#define SUPPORTERS_FILE "configs/csgo_project/supporters.cfg"

#define REWARD_ITEM_NAME_LENGTH 96

// Skin rarity tiers (launcher RarityTier): 0=Consumer(grey) .. 5=Covert(red).
#define SKIN_RARITY_COUNT 6

// Supporter roles, lowest to highest. Names match the website's tier ids.
#define ROLE_PLAYER 0
#define ROLE_DONATOR 1
#define ROLE_SUPPORTER 2
#define ROLE_COUNT 3

#define DROPS_CLAIM_KEY_LENGTH 96
#define DROPS_REPORT_PLAYERS 64   // the most the host takes in one report
#define DROPS_REPORT_LENGTH 4096  // room for all of them

// The launcher's item type for a skin (models.hpp InventoryItemType); the rest are cases and capsules.
#define INV_TYPE_SKIN 0

ConVar g_RewardsEnabledCvar;
ConVar g_RewardsUrlCvar;
ConVar g_RewardsOnForfeitCvar;
ConVar g_RewardsMinRoundShareCvar;

// Rounds of the series each roster player was in the game for (SteamID64 ->
// rounds), and the rounds played in total. A player must have been there for
// csgop_rewards_min_round_share of them to get match drops (25 Sep 2026).
StringMap g_RewardRoundsPresent;
int g_RewardRoundsTotal = 0;
ConVar g_RewardsAnnounceRarityCvar;
ConVar g_RewardsRarityColorsCvar;
ConVar g_DropsApiUrlCvar;
ConVar g_DropsApiTokenCvar;
ConVar g_DropsDailyLimitCvar;

ArrayList s_DonatorAuths;
ArrayList s_SupporterAuths;

// Role and today's drop count as the website last reported them, keyed by
// SteamID64. Filled when a player connects and after every match.
StringMap s_ApiRole;
StringMap s_ApiUsed;
int s_ApiLimit = -1;  // -1 = not heard from the website yet
// One key per finished series, so a report sent again can't pay twice.
char s_ClaimKey[DROPS_CLAIM_KEY_LENGTH];
// !drops: one look-up per player every DROPS_COMMAND_WAIT seconds.
#define DROPS_COMMAND_WAIT 20.0
int s_DropsCmdUser[MAXPLAYERS + 1];
float s_DropsCmdAt[MAXPLAYERS + 1];

// ---------------------------------------------------------------------------
// Lifecycle
// ---------------------------------------------------------------------------
void Rewards_OnPluginStart() {
  g_RewardsEnabledCvar = CreateConVar("csgop_rewards_enabled", "1",
      "If 1, item drops (cases + keys, donor bonus) are granted after every completed match.");
  g_RewardsUrlCvar = CreateConVar("csgop_rewards_url", "",
      "Base URL of the CS:GO Project coordinator hosting the inventory service, "
      ... "e.g. http://127.0.0.1:8080 — the plugin POSTs to <url>/v1/drops/match. Empty = disabled.");
  Rewards_RegisterOldCvars();
  g_DropsApiUrlCvar = CreateConVar("csgop_drops_api_url", "",
      "The website's internal DB API, e.g. https://db-api.example.com - where a player's role "
      ... "and !drops come from. Empty = roles only from donators.cfg/supporters.cfg.");
  g_DropsApiTokenCvar = CreateConVar("csgop_drops_api_token", "",
      "GAME_API_TOKEN from the DB API's .env on the VPS.", FCVAR_PROTECTED);
  g_DropsDailyLimitCvar = CreateConVar("csgop_drops_daily_limit", "40",
      "The daily limit !drops shows until the website or the host has said what it is. The host counts it.", _, true, 0.0);
  // A match that ends early (surrender, forfeit): since 29 Sep 2026 the
  // winning team still gets its drops and the team that gave up gets none
  // (25 to 29 Sep 2026 nobody got any). 1 = the losing team gets its loss
  // drops too, as before 25 Sep 2026.
  g_RewardsOnForfeitCvar = CreateConVar("csgop_rewards_on_forfeit", "0",
      "When a match ends by forfeit/surrender the winners always get their drops. 1 = the losing team gets its loss drops too; 0 = the losing team gets nothing.");
  g_RewardsMinRoundShareCvar = CreateConVar("csgop_rewards_min_round_share", "0.5",
      "Share of the rounds played a player must have been in the game for to get match drops (0 = no rule).",
      _, true, 0.0, true, 1.0);
  g_RewardRoundsPresent = new StringMap();
  g_RewardsAnnounceRarityCvar = CreateConVar("csgop_rewards_announce_rarity", "4",
      "Minimum skin rarity tier that is announced to the whole server when it drops "
      ... "(0=Consumer 1=Industrial 2=Mil-Spec 3=Restricted 4=Classified/pink 5=Covert/red). "
      ... "Set to 6 to disable server-wide announcements.", _, true, 0.0, true, 6.0);
  g_RewardsRarityColorsCvar = CreateConVar("csgop_rewards_rarity_colors", "08 0B 0C 0E 07 02",
      "Chat colour byte per rarity tier (Consumer Industrial Mil-Spec Restricted Classified "
      ... "Covert), as hex 01-10. This build renders only the single-byte palette, not "
      ... "\\x07RRGGBB true colour. Run csgop_colortest in-game to see what each byte looks "
      ... "like, then retune. 0A and 0D are rejected (newline/carriage return).");
  RegAdminCmd("csgop_givedrops", Command_GiveDrops, ADMFLAG_CHANGEMAP,
              "csgop_givedrops <steamid|name|@all> <win|loss> - asks the host for match drops for the player's role (needs your own right to give items; not counted against the daily limit)");
  RegAdminCmd("csgop_reload_rewards", Command_ReloadRewards, ADMFLAG_CHANGEMAP,
              "Reloads donators.cfg and supporters.cfg");
  RegAdminCmd("csgop_rewards_test", Command_RewardsTest, ADMFLAG_CHANGEMAP,
              "Asks the host whether it can give drops, without giving any");
  RegAdminCmd("csgop_colortest", Command_ColorTest, ADMFLAG_CHANGEMAP,
              "Prints every chat palette byte so the rarity colours can be tuned by eye");

  s_DonatorAuths = new ArrayList(ByteCountToCells(AUTH_LENGTH));
  s_SupporterAuths = new ArrayList(ByteCountToCells(AUTH_LENGTH));
  s_ApiRole = new StringMap();
  s_ApiUsed = new StringMap();

  RegConsoleCmd("sm_drops", Command_Drops, "Shows your membership and how many drops you have had today");

  LoadDonatorsFile();
}

/**
 * LEFT OVER, does nothing: settings this plugin no longer reads, the host has them now.
 * They stay registered so that the lines in each server's cfg, and the ones the
 * host sends with every match, do not print "unknown command".
 */
static void Rewards_RegisterOldCvars() {
  static const char old[][] = {
    "csgop_rewards_service_steamid", "csgop_rewards_win_cases", "csgop_rewards_loss_cases", "csgop_rewards_win_skins",
    "csgop_rewards_loss_skins", "csgop_rewards_player_win", "csgop_rewards_player_loss", "csgop_rewards_donator_win",
    "csgop_rewards_donator_loss", "csgop_rewards_supporter_win", "csgop_rewards_supporter_loss",
    "csgop_rewards_member_extras", "csgop_rewards_skin_rarity_weights", "csgop_rewards_case_exponent",
    "csgop_rewards_souvenir_exponent", "csgop_rewards_capsule_exponent", "csgop_drops_day_offset", "csgop_price_sheet_file"
  };
  for (int i = 0; i < sizeof(old); i++) {
    CreateConVar(old[i], "", "UNUSED: the host gives the drops.");
  }
  // Never shown to players, whatever an old cfg still puts in them.
  CreateConVar("csgop_rewards_api_token", "", "UNUSED: take it out of the cfg.", FCVAR_PROTECTED);
  CreateConVar("csgop_rewards_service_ptoken", "", "UNUSED: take it out of the cfg.", FCVAR_PROTECTED);
}
