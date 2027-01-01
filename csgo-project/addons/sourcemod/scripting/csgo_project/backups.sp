/**
 * =============================================================================
 * CS:GO Project — backups.sp
 *
 * Round backup/restore for disconnect & crash recovery, built on CS:GO's
 * native round backup system (mp_backup_round_file), the same underlying
 * mechanism get5 uses:
 *
 *  - The live cfg + StartGoingLive() set mp_backup_round_file so the game
 *    writes a backup file at the start of every round.
 *  - !stop: when BOTH teams request it, the most recent round backup is
 *    restored (csgop_stop_command_enabled to disable).
 *  - csgop_loadbackup <file> / csgop_listbackups for moderators.
 * =============================================================================
 */

/**
 * Stops the engine's per-round backup writes (used when backups are disabled
 * and when a match ends, so an idle server doesn't keep writing files).
 */
void StopRoundBackups() {
  ServerCommand("mp_backup_round_file \"\"");
}

/**
 * Clears away round backup files once a match is over (18 Nov 2026).
 *
 * The game writes one file per round (backup_match_<match>_roundNN.txt) into
 * the csgo folder, and nothing ever deleted them. Server 1 had 23,000, and its
 * map change for a new match had grown to over two minutes (server 4, with a
 * few hundred, took 11 seconds): the game looks through that folder while it
 * loads a map. A backup is only any use while its own match is being played,
 * so this runs half a minute after a match ends, while the server is idle:
 * every file of the match that just ended, and any other backup file over
 * 12 hours old (matches that ended without getting here, and the pile from
 * before this change).
 */
void CleanUpRoundBackups(const char[] endedMatchId) {
  int removed = 0;
  char path[PLATFORM_MAX_PATH];
  char prefix[PLATFORM_MAX_PATH];
  int prefixLen = 0;
  if (endedMatchId[0] != '\0') {
    Format(prefix, sizeof(prefix), "backup_match_%s_", endedMatchId);
    prefixLen = strlen(prefix);
  }
  int oldest = GetTime() - 12 * 60 * 60;
  DirectoryListing dir = OpenDirectory(".");
  if (dir == null) {
    return;
  }
  FileType type;
  while (dir.GetNext(path, sizeof(path), type)) {
    if (type != FileType_File || StrContains(path, "backup_match_") != 0) {
      continue;
    }
    bool ofEndedMatch = prefixLen > 0 && strncmp(path, prefix, prefixLen) == 0;
    if (!ofEndedMatch && GetFileTime(path, FileTime_LastChange) > oldest) {
      continue;  // another match's, still recent: it may be being played
    }
    if (DeleteFile(path)) {
      removed++;
    }
  }
  delete dir;
  if (removed > 0) {
    LogMessage("[CS:GO Project] Cleared %d round backup file(s) away after the match.", removed);
  }
}

// Command !stop: goes back to the start of the round, when both teams ask for
// it.
public Action Command_Stop(int client, int args) {
  if (!g_StopCommandEnabledCvar.BoolValue) {
    Csgop_Message(client, "The !stop command is disabled.");
    return Plugin_Handled;
  }
  if (!g_BackupSystemEnabledCvar.BoolValue) {
    Csgop_Message(client, "Round backups are disabled on this server.");
    return Plugin_Handled;
  }
  if (g_GameState != ContState_Live || !IsValidClient(client)) {
    return Plugin_Handled;
  }
  ContTeam team = GetClientMatchTeam(client);
  if (team != ContTeam_1 && team != ContTeam_2) {
    return Plugin_Handled;
  }

  int t = view_as<int>(team);
  if (!g_TeamWantsStop[t]) {
    g_TeamWantsStop[t] = true;
    Csgop_MessageToAll("{GREEN}%s{NORMAL} wants to restore the last round.", g_TeamNames[t]);
  }

  if (g_TeamWantsStop[TEAM1] && g_TeamWantsStop[TEAM2]) {
    g_TeamWantsStop[TEAM1] = false;
    g_TeamWantsStop[TEAM2] = false;
    RestoreLastRoundBackup(client);
  } else {
    int other = (t == TEAM1) ? TEAM2 : TEAM1;
    Csgop_MessageToAll("Waiting for {GREEN}%s{NORMAL} to also type {GREEN}!stop{NORMAL}.",
                      g_TeamNames[other]);
  }
  return Plugin_Handled;
}

void RestoreLastRoundBackup(int client) {
  // The engine tracks the last written backup file for us.
  ConVar lastBackup = FindConVar("mp_backup_round_file_last");
  char backupFile[PLATFORM_MAX_PATH];
  if (lastBackup != null) {
    lastBackup.GetString(backupFile, sizeof(backupFile));
  }
  if (strlen(backupFile) == 0) {
    Csgop_Message(client, "No round backup is available yet.");
    return;
  }
  LoadBackupFile(backupFile);
}

void LoadBackupFile(const char[] file) {
  ChangeState(ContState_PendingRestore);
  Csgop_MessageToAll("Restoring round backup {GREEN}%s{NORMAL}...", file);
  ServerCommand("mp_backup_restore_load_file \"%s\"", file);

  char details[256], escaped[192];
  JsonEscape(file, escaped, sizeof(escaped));
  Format(details, sizeof(details), "\"file\": \"%s\"", escaped);
  SendRemoteEvent("backup_restored", details);
}

public Action Command_LoadBackup(int client, int args) {
  if (args < 1) {
    ReplyToCommand(client, "[CS:GO Project] Usage: csgop_loadbackup <file>");
    return Plugin_Handled;
  }
  if (g_GameState == ContState_None) {
    ReplyToCommand(client, "[CS:GO Project] No match is loaded; load the match config first.");
    return Plugin_Handled;
  }
  char file[PLATFORM_MAX_PATH];
  GetCmdArg(1, file, sizeof(file));
  if (!FileExists(file)) {
    ReplyToCommand(client, "[CS:GO Project] Backup file not found: %s", file);
    return Plugin_Handled;
  }
  LoadBackupFile(file);
  return Plugin_Handled;
}

// Command: lists the saved rounds.
public Action Command_ListBackups(int client, int args) {
  char prefix[PLATFORM_MAX_PATH];
  Format(prefix, sizeof(prefix), "backup_match_%s", g_MatchID);

  DirectoryListing dir = OpenDirectory(".");
  if (dir == null) {
    ReplyToCommand(client, "[CS:GO Project] Could not open the game directory.");
    return Plugin_Handled;
  }
  int found = 0;
  char entry[PLATFORM_MAX_PATH];
  FileType type;
  while (dir.GetNext(entry, sizeof(entry), type)) {
    if (type == FileType_File && StrContains(entry, prefix) == 0) {
      ReplyToCommand(client, "  %s", entry);
      found++;
    }
  }
  delete dir;
  ReplyToCommand(client, "[CS:GO Project] %d backup file(s) for match %s.", found, g_MatchID);
  return Plugin_Handled;
}
