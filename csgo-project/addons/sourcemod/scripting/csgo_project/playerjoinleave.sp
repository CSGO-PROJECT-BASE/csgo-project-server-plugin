/**
 * =============================================================================
 * CS:GO Project — playerjoinleave.sp
 *
 * Players joining and leaving: who is let in, who is kicked, putting them on their
 * team, and everything that has to happen when they go. Also the plugin's other
 * per-player hooks (chat, key presses, settings).
 * =============================================================================
 */

// ---------------------------------------------------------------------------
// Client lifecycle: whitelist enforcement + team placement
// ---------------------------------------------------------------------------
// On the deathmatch server, each player's saved guns arrive here.
public void OnClientCookiesCached(int client) {
  // Deathmatch server: the player's saved guns can be read now.
  DM_OnClientCookiesCached(client);
}

public void OnClientPutInServer(int client) {
  // A new person in this slot: nothing cached for whoever had it before may
  // be used for them (10 Nov 2026, see GetAuth in util.sp).
  g_ClientAuthCache[client][0] = '\0';
  g_ClientAuthCacheUserId[client] = 0;
  Guard_OnClientPutInServer(client);
  SteamConfirm_OnClientPutInServer(client);
  Afk_OnClientPutInServer(client);
  // Deathmatch server: saved guns are fetched again for the new player.
  DM_OnClientPutInServer(client);
}

public void OnClientSettingsChanged(int client) {
  // Name and settings change spam (serverguard.sp, 22 Dec 2026): a player
  // over the limit is kicked and nothing more is done for them.
  if (Guard_OnClientSettingsChanged(client)) {
    return;
  }
  // The engine re-applies the client's own name here; put the forced one back.
  Names_OnClientSettingsChanged(client);
  // A userinfo change is how a player sets their own clan tag; in a
  // League match the team tag from the launcher goes back on.
  Branding_OnClientSettingsChanged(client);
}

public Action OnClientSayCommand(int client, const char[] command, const char[] sArgs) {
  // "rtv" typed without the ! on a casual server (casual.sp). The line still
  // goes to chat, so everybody sees who asked.
  Casual_OnSay(client, sArgs);
  // Chat flood limit (serverguard.sp).
  Action guard = Guard_OnSay(client);
  if (guard == Plugin_Continue) {
    // The line reaches chat, so it is kept for abusive chat reports
    // (chatlog.sp, 9 Dec 2026).
    ChatLog_OnSay(client, command, sArgs);
  }
  return guard;
}

public Action OnPlayerRunCmd(int client, int &buttons, int &impulse, float vel[3],
                             float angles[3], int &weapon, int &subtype, int &cmdnum,
                             int &tickcount, int &seed, int mouse[2]) {
  Afk_OnRunCmd(client, buttons, mouse);
  return Plugin_Continue;
}

// A player is in: checks whether they belong in this match and sets them up.
public void OnClientPostAdminCheck(int client) {
  if (!IsAuthedPlayer(client) || IsFakeClient(client)) {
    return;
  }

  char auth[AUTH_LENGTH];
  if (!GetAuth(client, auth, sizeof(auth))) {
    return;
  }

  // Supporter role and today's drop count from the website, fetched now so
  // they are known when the match ends (rewards_roles.sp).
  Rewards_OnPlayerAuthed(auth);

  // Abandoners are banned from the server for the remainder of the match and
  // may not reconnect (moderators are never in the abandon roster, so this can
  // never lock a moderator out).
  // Removed for team kills / team damage (teamharm.sp): same rejoin block,
  // but the message never gives the reason.
  // Banned from the whole community while this server was up
  // (communityban.sp). Checked first: it outranks everything below, and it
  // applies to everybody, whatever list they are on.
  if (CommunityBan_IsBanned(auth)) {
    KickClientOffWhitelist(client, COMMUNITYBAN_REJOIN_MESSAGE);
    return;
  }
  if (TeamHarm_WasRemoved(auth)) {
    KickClientOffWhitelist(client, TEAMHARM_REJOIN_MESSAGE);
    return;
  }
  if (IsAuthBanned(auth)) {
    KickClientOffWhitelist(client, "You have been banned from this match for abandoning it.");
    return;
  }
  // Back in the match: when they left no longer matters (lastround.sp).
  LastRound_OnRejoin(auth);

  // Moderators may always join (they are moved to spectator when a match is
  // running and they are not part of it). They are permanently whitelisted.
  bool isModerator = IsAuthModerator(auth);

  if (g_GameState == ContState_None) {
    if (g_KickWhenNoMatchLoadedCvar.BoolValue && !isModerator) {
      KickClientOffWhitelist(client, "No match is currently loaded on this server");
    }
    return;
  }

  ContTeam team = GetAuthMatchTeam(auth);
  if (team == ContTeam_None && !isModerator) {
    if (g_CheckAuthsCvar.BoolValue) {
      KickClientOffWhitelist(client, "You are not part of this match");
    }
    return;
  }

  // Track the player's name for stats/reporting payloads (the launcher
  // username when the match config carried one), then force it in-game.
  Names_TrackClient(client, auth);
  Names_EnforceClient(client);
  Branding_ApplyClanTag(client);

  // Delay team placement until the player is fully in-game.
  CreateTimer(1.0, Timer_PlacePlayer, GetClientUserId(client));
}

public Action Timer_PlacePlayer(Handle timer, int userid) {
  int client = GetClientOfUserId(userid);
  if (client == 0 || !IsValidClient(client)) {
    return Plugin_Handled;
  }
  CheckClientTeam(client);
  if (g_GameState == ContState_Warmup || g_GameState == ContState_PreVeto) {
    Csgop_Message(client, "Welcome to the match! Type {GREEN}!ready{NORMAL} when you are ready to begin.");
    CheckCountdownAllPlayersConnected();
  }
  return Plugin_Handled;
}

void KickClientOffWhitelist(int client, const char[] reason) {
  LogMessage("[CS:GO Project] Kicking %L: %s", client, reason);
  KickClient(client, "[CS:GO Project] %s", reason);
}

// A player left: saves their numbers and tidies up.
public void OnClientDisconnect(int client) {
  BadReg_OnClientDisconnect(client);
  CoachView_OnClientDisconnect(client);
  if (IsValidClient(client) && !IsFakeClient(client)) {
    char auth[AUTH_LENGTH];
    if (GetAuth(client, auth, sizeof(auth))) {
      strcopy(g_LastKickedAuth, sizeof(g_LastKickedAuth), auth);
      GetClientName(client, g_LastKickedName, sizeof(g_LastKickedName));
      // Persist this player's stats snapshot before the index is reused.
      FlushClientStats(client);
      // Mid-match disconnect: warn their team and (re)start the abandon clock.
      if (IsMatchLive()) {
        NotifyAbandonStartedIfRoster(client);
        // Which round they left in, and whether they were dead (lastround.sp).
        if (GetAuthRosterTeam(auth) != ContTeam_None) {
          LastRound_OnRosterLeave(client, auth);
        }
      }
    }
  }
  // 7 Oct 2026: both teams gone, one of them long before the other. The team
  // that stayed is given the win here, while the score is still on the board,
  // instead of the match going back to warmup with no result (see emptymatch.sp).
  bool forfeitGiven = AwardForfeitIfOtherTeamGone(client);

  g_ClientReady[client] = false;
  g_ClientVotedSurrender[client] = false;
  g_ClientAuthCache[client][0] = '\0';
  g_ClientAuthCacheUserId[client] = 0;
  // 7 Oct 2026: this slot's damage figures for the round go with the player.
  // They used to stay, so anyone else taking the slot in
  // the same round was shown the leaver's damage in the round report.
  ClearClientRoundDamage(client);
  Names_OnClientDisconnect(client);

  // Once the match is over and every non-moderator has left, tear down the
  // match whitelist (requirement: whitelist removed after match concludes).
  if (g_PendingWhitelistClear) {
    CreateTimer(1.0, Timer_CheckWhitelistTeardown);
  }

  // If every match player abandons a running match, the empty server resets
  // itself back to warmup while the plugin would keep saying LIVE. Check
  // shortly after each mid-match disconnect and re-sync if nobody is left.
  if (!forfeitGiven && IsPostReadyMatchState()) {
    CreateTimer(2.0, Timer_CheckMatchAbandoned);
  }

  // Casual server: their !rtv no longer counts (casual.sp).
  Casual_OnClientDisconnect(client);
  // Deathmatch server: this slot forgets the leaver's guns (they stay saved).
  DM_OnClientDisconnect(client);
}
