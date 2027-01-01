/**
 * =============================================================================
 * CS:GO Project — communityban.sp
 *
 * Community bans reach the game server (added 4 October 2026).
 *
 * When an admin bans somebody in the admin launcher, the host sends this
 * server one command over rcon straight away:
 *
 *   csgop_communityban <steamid64> [reason]
 *
 * This module then:
 *   1. Kicks that player if they are on this server. The kick message says
 *      they are banned and gives the reason the admin typed.
 *   2. Tells everybody else in chat that the player was banned and removed.
 *   3. Stops them joining this server again, for as long as the server stays
 *      up or until the host sends csgop_communityunban for them.
 *
 * The host sends the command to every server in its pool, because that is
 * faster than working out which one the player is on. A server the player is
 * not on only remembers the ban.
 *
 * Both commands are server commands: they can be run from rcon and the server
 * console only, never by a player.
 *
 * The list is kept in memory. A restarted server forgets it, which is fine:
 * the host refuses banned players at matchmaking, so they never get onto a
 * roster in the first place. This list is for the match they were already in.
 * =============================================================================
 */

#define COMMUNITYBAN_REJOIN_MESSAGE "You are banned from CS:GO Project."
#define COMMUNITYBAN_MAX_REMEMBERED 512

ArrayList g_CommunityBanned;    // SteamID64s the host has told us are banned.

void CommunityBan_OnPluginStart() {
  g_CommunityBanned = new ArrayList(ByteCountToCells(AUTH_LENGTH));
  RegServerCmd("csgop_communityban", Command_CommunityBan,
               "csgop_communityban <steamid64> [reason] - removes a community-banned player and keeps them out");
  RegServerCmd("csgop_communityunban", Command_CommunityUnban,
               "csgop_communityunban <steamid64> - lets a player join again after their community ban is lifted");
}

bool CommunityBan_IsBanned(const char[] auth) {
  return g_CommunityBanned != null && g_CommunityBanned.FindString(auth) != -1;
}

static bool CommunityBan_LooksLikeSteamId64(const char[] text) {
  int length = strlen(text);
  if (length != 17) {
    return false;
  }
  for (int i = 0; i < length; i++) {
    if (text[i] < '0' || text[i] > '9') {
      return false;
    }
  }
  return true;
}

// Command from the host: a player was banned, so remove them.
public Action Command_CommunityBan(int args) {
  if (args < 1) {
    PrintToServer("csgop_communityban: usage: csgop_communityban <steamid64> [reason]");
    return Plugin_Handled;
  }

  char auth[AUTH_LENGTH];
  GetCmdArg(1, auth, sizeof(auth));
  if (!CommunityBan_LooksLikeSteamId64(auth)) {
    PrintToServer("csgop_communityban: refused, \"%s\" is not a SteamID64", auth);
    return Plugin_Handled;
  }

  // Everything after the id is the reason, however many words it is.
  char reason[192];
  reason[0] = '\0';
  for (int i = 2; i <= args; i++) {
    char word[64];
    GetCmdArg(i, word, sizeof(word));
    if (reason[0] != '\0') {
      StrCat(reason, sizeof(reason), " ");
    }
    StrCat(reason, sizeof(reason), word);
  }
  TrimString(reason);

  if (!CommunityBan_IsBanned(auth)) {
    // Oldest out first, so the list can never grow without limit.
    if (g_CommunityBanned.Length >= COMMUNITYBAN_MAX_REMEMBERED) {
      g_CommunityBanned.Erase(0);
    }
    g_CommunityBanned.PushString(auth);
  }

  // On the abandon ban list too when they are part of this match. Added
  // BEFORE the kick, because the disconnect handler reads that list to decide
  // whether to start the reconnect countdown and announce it.
  if (g_GameState != ContState_None && GetAuthRosterTeam(auth) != ContTeam_None && !IsAuthBanned(auth)) {
    g_BannedAuths.PushString(auth);
  }

  int client = FindClientByAuth(auth);
  if (client == -1) {
    LogMessage("[CS:GO Project] Community ban recorded for %s (not on this server).", auth);
    PrintToServer("csgop_communityban: recorded %s, not on this server", auth);
    return Plugin_Handled;
  }

  char name[MAX_NAME_LENGTH];
  GetClientName(client, name, sizeof(name));
  LogMessage("[CS:GO Project] Community ban: removing %s (%s). Reason: %s",
             name, auth, reason[0] != '\0' ? reason : "none given");

  if (reason[0] != '\0') {
    KickClient(client, "You have been banned from CS:GO Project. Reason: %s", reason);
  } else {
    KickClient(client, "You have been banned from CS:GO Project.");
  }
  Csgop_MessageToAll("{LIGHT_RED}%s{NORMAL} has been {LIGHT_RED}banned{NORMAL} from CS:GO Project and removed from this match.",
                    name);
  PrintToServer("csgop_communityban: kicked %s", auth);
  return Plugin_Handled;
}

public Action Command_CommunityUnban(int args) {
  if (args < 1) {
    PrintToServer("csgop_communityunban: usage: csgop_communityunban <steamid64>");
    return Plugin_Handled;
  }
  char auth[AUTH_LENGTH];
  GetCmdArg(1, auth, sizeof(auth));
  int index = g_CommunityBanned.FindString(auth);
  if (index == -1) {
    PrintToServer("csgop_communityunban: %s was not on the list", auth);
    return Plugin_Handled;
  }
  g_CommunityBanned.Erase(index);
  LogMessage("[CS:GO Project] Community ban lifted for %s.", auth);
  PrintToServer("csgop_communityunban: lifted %s", auth);
  return Plugin_Handled;
}
