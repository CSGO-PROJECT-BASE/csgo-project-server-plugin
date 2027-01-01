/**
 * =============================================================================
 * CS:GO Project — deathmatch_buymenu.sp
 *
 * The deathmatch server's buy menu and saved guns.
 * =============================================================================
 */

// ---------------------------------------------------------------------------
// Buy menu and saved guns (2 Nov 2026)
// ---------------------------------------------------------------------------
/*
 * Why there was no buy menu: the game's own deathmatch only lets you buy
 * while you still have spawn protection (mp_buy_during_immunity 1). Spawn
 * protection was taken off this server on 25 Oct 2026
 * (mp_respawn_immunitytime 0), so nobody ever had any time to buy.
 *
 * How it works now:
 *   - The buy menu (B) opens anywhere and at any time. Spawn protection stays
 *     off.
 *   - Guns are free. The plugin hands the gun over itself, so no money is
 *     ever taken.
 *   - For csgop_dm_buy_seconds (15) seconds after you spawn, and until you
 *     first shoot, a gun you pick goes straight into your hands.
 *   - After that, picking a gun does not change what you are holding (no
 *     swapping guns in the middle of a fight). It is saved for your next
 *     spawn instead, and chat tells you so.
 *   - Every gun you pick is saved, one rifle (or SMG, shotgun, sniper,
 *     machine gun) and one pistol. You spawn with them every time, also after
 *     a map change, a reconnect or a server restart. They are saved against
 *     your Steam account with SourceMod's clientprefs; if a server ever runs
 *     without clientprefs they are still kept until that server restarts.
 *   - Grenades stay off, as in the game's own deathmatch. Armour is free.
 *   - Bots buy the way they always have.
 *   - 4 Dec 2026: only a gun the player clicks in the buy menu is saved. The
 *     game's own deathmatch "random weapons" option (cl_dm_buyrandomweapons,
 *     toggled with the use key) makes the game buy a random rifle and pistol
 *     a moment after every spawn, and so can rebuy and autobuy. Those buys
 *     came through here like a real pick inside the 15 seconds, so they were
 *     saved and handed over, and the player's own pick was lost every life
 *     (4 Dec 2026). Now a buy only counts when the player's own
 *     "buy" command arrived in the same server tick; any other buy is
 *     refused and the saved guns are kept.
 */

// Every gun the buy menu can hand out: the name the game uses, its item
// number, which slot it goes in and the name shown in chat.
char g_DMGunAlias[][] = {
  "glock", "hkp2000", "usp_silencer", "p250", "cz75a", "fiveseven", "tec9", "deagle", "revolver", "elite",
  "ak47", "m4a1", "m4a1_silencer", "galilar", "famas", "sg556", "aug", "awp", "ssg08", "scar20", "g3sg1",
  "mac10", "mp9", "mp7", "mp5sd", "ump45", "p90", "bizon",
  "nova", "xm1014", "sawedoff", "mag7", "m249", "negev"
};
int g_DMGunDef[] = {
  4, 32, 61, 36, 63, 3, 30, 1, 64, 2,
  7, 16, 60, 13, 10, 39, 8, 9, 40, 38, 11,
  17, 34, 33, 23, 24, 19, 26,
  35, 25, 29, 27, 14, 28
};
int g_DMGunSlot[] = {
  1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0
};
char g_DMGunName[][] = {
  "Glock-18", "P2000", "USP-S", "P250", "CZ75-Auto", "Five-SeveN", "Tec-9", "Desert Eagle", "R8 Revolver",
  "Dual Berettas",
  "AK-47", "M4A4", "M4A1-S", "Galil AR", "FAMAS", "SG 553", "AUG", "AWP", "SSG 08", "SCAR-20", "G3SG1",
  "MAC-10", "MP9", "MP7", "MP5-SD", "UMP-45", "P90", "PP-Bizon",
  "Nova", "XM1014", "Sawed-Off", "MAG-7", "M249", "Negev"
};

ConVar g_DMBuySecondsCvar;
Handle g_DMGunsCookie = null;
// SteamID64 -> "rifle;pistol". Kept for the life of the server, so a map
// change or a reconnect never loses a pick even before clientprefs answers.
StringMap g_DMSavedGuns = null;
// The saved gun per slot as a place in the list above plus one (0 = none).
int g_DMSaved[MAXPLAYERS + 1][2];
bool g_DMSavedLoaded[MAXPLAYERS + 1];
bool g_DMCookieBehind[MAXPLAYERS + 1];
// Slots (rifle, pistol) the player picked this visit before their saved guns
// had loaded. Those picks win; the other slot comes from what was saved.
bool g_DMPickedEarly[MAXPLAYERS + 1][2];
float g_DMSpawnedAt[MAXPLAYERS + 1];
bool g_DMHasFired[MAXPLAYERS + 1];
bool g_DMToldHowToBuy[MAXPLAYERS + 1];
// The server tick of the player's last own "buy" command (buy menu click or a
// typed buy). A buy in any other tick came from the game itself (random
// weapons, rebuy, autobuy) and is not a pick. -1 = none.
int g_DMOwnBuyTick[MAXPLAYERS + 1];

// Sets up the free guns.
void DM_BuyOnPluginStart() {
  g_DMBuySecondsCvar = CreateConVar("csgop_dm_buy_seconds", "15",
      "Deathmatch server: for this many seconds after spawning (and until they first shoot) a gun a player "
      ... "picks from the buy menu goes straight into their hands. After that the pick is saved for their next "
      ... "spawn instead. 0 = guns always go straight into their hands.", _, true, 0.0, true, 600.0);
  g_DMSavedGuns = new StringMap();
  if (GetFeatureStatus(FeatureType_Native, "RegClientCookie") == FeatureStatus_Available) {
    g_DMGunsCookie = RegClientCookie("csgop_dm_guns",
        "Deathmatch server: the rifle and pistol this player spawns with", CookieAccess_Private);
  } else {
    LogMessage("[CS:GO Project] clientprefs is not loaded: deathmatch guns are kept until the server "
               ... "restarts, not for good.");
  }
  HookEvent("player_spawn", DM_Event_PlayerSpawn, EventHookMode_Post);
  HookEvent("weapon_fire", DM_Event_WeaponFire, EventHookMode_Post);
  // 4 Dec 2026: tells a player's own buy apart from the game's random ones.
  AddCommandListener(DM_Command_Buy, "buy");
  for (int i = 1; i <= MaxClients; i++) {
    DM_ResetClient(i);
  }
}

static void DM_ResetClient(int client) {
  g_DMSaved[client][DM_SLOT_PRIMARY] = 0;
  g_DMSaved[client][DM_SLOT_SECONDARY] = 0;
  g_DMSavedLoaded[client] = false;
  g_DMCookieBehind[client] = false;
  g_DMPickedEarly[client][DM_SLOT_PRIMARY] = false;
  g_DMPickedEarly[client][DM_SLOT_SECONDARY] = false;
  g_DMSpawnedAt[client] = 0.0;
  g_DMHasFired[client] = false;
  g_DMToldHowToBuy[client] = false;
  g_DMOwnBuyTick[client] = -1;
}

/**
 * The player's own "buy" command (the buy menu sends "buy unused <slot>").
 * Runs just before the game handles it, in the same tick as the
 * CS_OnBuyCommand it leads to.
 */
public Action DM_Command_Buy(int client, const char[] command, int argc) {
  if (client > 0 && client <= MaxClients) {
    g_DMOwnBuyTick[client] = GetGameTickCount();
  }
  return Plugin_Continue;
}

void DM_OnClientPutInServer(int client) {
  DM_ResetClient(client);
}

void DM_OnClientDisconnect(int client) {
  DM_ResetClient(client);
}

/** The gun's place in the list, from "ak47" or "weapon_ak47". -1 = not a gun we hand out. */
static int DM_FindGun(const char[] weapon) {
  int start = (StrContains(weapon, "weapon_", false) == 0) ? 7 : 0;
  for (int i = 0; i < sizeof(g_DMGunAlias); i++) {
    if (StrEqual(weapon[start], g_DMGunAlias[i], false)) {
      return i;
    }
  }
  return -1;
}

/** Reads "rifle;pistol" into saved[slot] (a place in the gun list plus one, 0 = none). */
static void DM_ParseSaved(const char[] value, int saved[2]) {
  saved[DM_SLOT_PRIMARY] = 0;
  saved[DM_SLOT_SECONDARY] = 0;
  char parts[2][32];
  int count = ExplodeString(value, ";", parts, sizeof(parts), sizeof(parts[]));
  for (int i = 0; i < count && i < 2; i++) {
    int gun = DM_FindGun(parts[i]);
    if (gun != -1) {
      saved[g_DMGunSlot[gun]] = gun + 1;
    }
  }
}

static void DM_SavedText(int client, char[] value, int maxlen) {
  int primary = g_DMSaved[client][DM_SLOT_PRIMARY] - 1;
  int secondary = g_DMSaved[client][DM_SLOT_SECONDARY] - 1;
  char rifle[32];
  char pistol[32];
  if (primary >= 0) {
    strcopy(rifle, sizeof(rifle), g_DMGunAlias[primary]);
  }
  if (secondary >= 0) {
    strcopy(pistol, sizeof(pistol), g_DMGunAlias[secondary]);
  }
  Format(value, maxlen, "%s;%s", rifle, pistol);
}

/**
 * Fetches the player's saved guns once per visit (tried again on each spawn
 * and buy, and when clientprefs has them, until it works).
 *
 * 10 Nov 2026 (round 2): a gun picked in the first second or two after
 * joining, before this had worked, used to be saved straight away with the
 * other slot still empty, which wiped the saved gun for that slot (pick a
 * rifle, lose your saved pistol). Now a pick made before this has worked
 * only sets its own slot (g_DMPickedEarly); here the other slot is filled in
 * from what was saved, and only then is the whole pair saved again.
 */
static void DM_LoadSaved(int client) {
  if (g_DMSavedLoaded[client]) {
    return;
  }
  char auth[AUTH_LENGTH];
  if (!GetAuth(client, auth, sizeof(auth))) {
    return;
  }
  char value[64];
  value[0] = '\0';
  if (!g_DMSavedGuns.GetString(auth, value, sizeof(value)) && g_DMGunsCookie != null) {
    if (!AreClientCookiesCached(client)) {
      return;  // not here yet; tried again on the next spawn or buy, or when it arrives
    }
    GetClientCookie(client, g_DMGunsCookie, value, sizeof(value));
  }
  int saved[2];
  DM_ParseSaved(value, saved);
  bool pickedEarly = false;
  for (int slot = 0; slot < 2; slot++) {
    if (g_DMPickedEarly[client][slot]) {
      pickedEarly = true;  // picked this visit: keep it
    } else {
      g_DMSaved[client][slot] = saved[slot];
    }
    g_DMPickedEarly[client][slot] = false;
  }
  g_DMSavedLoaded[client] = true;
  if (pickedEarly) {
    DM_StoreSaved(client);  // the early pick plus the saved gun for the other slot
  }
}

/** Writes the saved guns to clientprefs once it is ready for this player. */
static void DM_WriteCookie(int client) {
  if (g_DMGunsCookie == null) {
    return;
  }
  if (!AreClientCookiesCached(client)) {
    g_DMCookieBehind[client] = true;
    return;
  }
  char value[64];
  DM_SavedText(client, value, sizeof(value));
  SetClientCookie(client, g_DMGunsCookie, value);
  g_DMCookieBehind[client] = false;
}

/** Saves both slots as they are now (kept for the server's life and in clientprefs). */
static void DM_StoreSaved(int client) {
  char value[64];
  DM_SavedText(client, value, sizeof(value));
  char auth[AUTH_LENGTH];
  if (GetAuth(client, auth, sizeof(auth))) {
    g_DMSavedGuns.SetString(auth, value);
  }
  DM_WriteCookie(client);
}

/**
 * Saves a picked gun. Before the player's saved guns have loaded, only the
 * picked slot is set and remembered (DM_LoadSaved fills in the other slot
 * and saves the pair once they arrive), so a saved gun is never wiped.
 */
static void DM_SaveGun(int client, int gun) {
  int slot = g_DMGunSlot[gun];
  g_DMSaved[client][slot] = gun + 1;
  if (!g_DMSavedLoaded[client]) {
    g_DMPickedEarly[client][slot] = true;
    return;
  }
  DM_StoreSaved(client);
}

/**
 * clientprefs has this player's saved guns now (OnClientCookiesCached). Loads
 * them straight away, so a pick made before they arrived is merged with them
 * and saved without waiting for the next spawn.
 */
void DM_OnClientCookiesCached(int client) {
  if (!DM_IsOn() || client <= 0 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client)) {
    return;
  }
  DM_LoadSaved(client);
  if (g_DMCookieBehind[client]) {
    DM_WriteCookie(client);
  }
}

/** True while a pick still goes straight into the player's hands. */
static bool DM_BuyWindowOpen(int client) {
  if (!IsPlayerAlive(client) || GetClientTeam(client) < CS_TEAM_T) {
    return false;
  }
  int seconds = g_DMBuySecondsCvar.IntValue;
  if (seconds <= 0) {
    return true;
  }
  return !g_DMHasFired[client] && GetGameTime() - g_DMSpawnedAt[client] <= float(seconds);
}

/**
 * Puts the gun in the player's hands, replacing whatever is in that slot.
 * Nothing happens if they already hold that exact gun.
 */
static void DM_GiveGun(int client, int gun, bool takeOut) {
  int slot = g_DMGunSlot[gun];
  int current = GetPlayerWeaponSlot(client, slot);
  if (current != -1) {
    if (GetEntProp(current, Prop_Send, "m_iItemDefinitionIndex") == g_DMGunDef[gun]) {
      if (takeOut) {
        ClientCommand(client, slot == DM_SLOT_PRIMARY ? "slot1" : "slot2");
      }
      return;
    }
    // Taken away, not dropped, so no guns pile up on the floor.
    RemovePlayerItem(client, current);
    RemoveEntity(current);
  }
  char classname[48];
  Format(classname, sizeof(classname), "weapon_%s", g_DMGunAlias[gun]);
  if (GivePlayerItem(client, classname) == -1) {
    LogMessage("[CS:GO Project] Deathmatch: could not give %s to %L.", classname, client);
    return;
  }
  if (takeOut) {
    ClientCommand(client, slot == DM_SLOT_PRIMARY ? "slot1" : "slot2");
  }
}

/** Every purchase: only the deathmatch server has something to say about it. */
public Action CS_OnBuyCommand(int client, const char[] weapon) {
  return DM_IsOn() ? DM_OnBuyCommand(client, weapon) : Plugin_Continue;
}

/**
 * Called from CS_OnBuyCommand above on the deathmatch server.
 * Guns are handed over by the plugin (free, and saved); armour and the zeus
 * are left to the game but only inside the same window.
 */
Action DM_OnBuyCommand(int client, const char[] weapon) {
  if (!IsValidClient(client) || IsFakeClient(client)) {
    return Plugin_Continue;
  }
  // 4 Dec 2026: a buy the player did not ask for in this tick is the game's
  // own random weapons (or rebuy / autobuy). Refused, and nothing is saved,
  // so the guns they picked stay theirs.
  if (g_DMOwnBuyTick[client] != GetGameTickCount()) {
    return Plugin_Handled;
  }
  bool open = DM_BuyWindowOpen(client);
  int gun = DM_FindGun(weapon);
  if (gun == -1) {
    if (open) {
      return Plugin_Continue;
    }
    if (IsPlayerAlive(client)) {
      Csgop_Message(client, "You can only buy in the first %d seconds after you spawn, before you shoot.",
                   g_DMBuySecondsCvar.IntValue);
    }
    return Plugin_Handled;
  }
  // Fetch what was saved before, so picking a rifle never forgets the pistol.
  DM_LoadSaved(client);
  DM_SaveGun(client, gun);
  if (open) {
    DM_GiveGun(client, gun, true);
  } else {
    Csgop_Message(client, "Saved {GREEN}%s{NORMAL} for your next spawn. A new gun only goes straight into your "
                 ... "hands in the first %d seconds after you spawn, before you shoot.",
                 g_DMGunName[gun], g_DMBuySecondsCvar.IntValue);
  }
  return Plugin_Handled;
}

// A player is back: gives the guns they chose.
public void DM_Event_PlayerSpawn(Event event, const char[] name, bool dontBroadcast) {
  if (!DM_IsOn()) {
    return;
  }
  int client = GetClientOfUserId(event.GetInt("userid"));
  if (!IsValidClient(client)) {
    return;
  }
  g_DMSpawnedAt[client] = GetGameTime();
  g_DMHasFired[client] = false;
  // Guns are free, but the buy menu only lets you click what it thinks you
  // can afford, and bots buy straight away. Money never goes down here.
  if (GetEntProp(client, Prop_Send, "m_iAccount") < DM_MONEY) {
    SetEntProp(client, Prop_Send, "m_iAccount", DM_MONEY);
  }
  if (!IsFakeClient(client)) {
    // A moment later, once the game has handed out its own pistol and knife.
    CreateTimer(0.1, DM_Timer_GiveSaved, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
  }
}

// Gives them a moment later, when the game is ready.
public Action DM_Timer_GiveSaved(Handle timer, int userid) {
  int client = GetClientOfUserId(userid);
  if (client <= 0 || !IsClientInGame(client) || !IsPlayerAlive(client) || GetClientTeam(client) < CS_TEAM_T ||
      !DM_IsOn()) {
    return Plugin_Stop;
  }
  DM_LoadSaved(client);
  if (g_DMCookieBehind[client]) {
    DM_WriteCookie(client);
  }
  int primary = g_DMSaved[client][DM_SLOT_PRIMARY] - 1;
  int secondary = g_DMSaved[client][DM_SLOT_SECONDARY] - 1;
  if (secondary >= 0) {
    DM_GiveGun(client, secondary, primary < 0);
  }
  if (primary >= 0) {
    DM_GiveGun(client, primary, true);
  }
  if (!g_DMToldHowToBuy[client]) {
    g_DMToldHowToBuy[client] = true;
    Csgop_Message(client, "Press {GREEN}B{NORMAL} to pick your guns. They are free, and you spawn with them every time.");
  }
  return Plugin_Stop;
}

public void DM_Event_WeaponFire(Event event, const char[] name, bool dontBroadcast) {
  if (!DM_IsOn()) {
    return;
  }
  int client = GetClientOfUserId(event.GetInt("userid"));
  if (client > 0 && client <= MaxClients) {
    g_DMHasFired[client] = true;
  }
}
