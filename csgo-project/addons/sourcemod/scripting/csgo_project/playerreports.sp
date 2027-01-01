/**
 * =============================================================================
 * CS:GO Project — playerreports.sp
 *
 * Players reporting players in game: !report and .report.
 * =============================================================================
 */

#define REPORTS_LOG_FILE "logs/csgo_project_reports.log"

// ---------------------------------------------------------------------------
// Section 10: player report system (!report PLAYERNAME REASON)
// ---------------------------------------------------------------------------

// Command !report: opens the report menu.
public Action Command_Report(int client, int args) {
  if (!IsValidClient(client)) {
    return Plugin_Handled;
  }
  if (args < 2) {
    Csgop_Message(client, "Usage: {GREEN}!report PLAYERNAME REASON{NORMAL}");
    return Plugin_Handled;
  }
  // 7 Oct 2026: one report per player every 30 seconds. Every report writes
  // to a file and is sent to the host, and with no limit one player could
  // flood both from the console.
  static int s_ReportUser[MAXPLAYERS + 1];
  static float s_ReportAt[MAXPLAYERS + 1];
  int reporterUserId = GetClientUserId(client);
  float reportNow = GetEngineTime();
  if (s_ReportUser[client] == reporterUserId && reportNow - s_ReportAt[client] < 30.0) {
    Csgop_Message(client, "You have just sent a report. You can send another in {GREEN}%d{NORMAL} seconds.",
                 RoundToCeil(30.0 - (reportNow - s_ReportAt[client])));
    return Plugin_Handled;
  }

  char targetInput[MAX_NAME_LENGTH];
  GetCmdArg(1, targetInput, sizeof(targetInput));

  // Fuzzy/partial single-target name matching, mirroring get5's conventions.
  int target = FindConnectedPlayerByName(targetInput, client);
  if (target == -1) {
    Csgop_Message(client, "No connected player matched {LIGHT_RED}%s{NORMAL}.", targetInput);
    return Plugin_Handled;
  }
  if (target == -2) {
    Csgop_Message(client, "Multiple players matched {LIGHT_RED}%s{NORMAL}; be more specific.", targetInput);
    return Plugin_Handled;
  }
  if (target == client) {
    Csgop_Message(client, "You cannot report yourself.");
    return Plugin_Handled;
  }

  // Everything after the name is the reason.
  char reason[256];
  GetCmdArg(2, reason, sizeof(reason));
  char extra[192];
  for (int i = 3; i <= args; i++) {
    GetCmdArg(i, extra, sizeof(extra));
    StrCat(reason, sizeof(reason), " ");
    StrCat(reason, sizeof(reason), extra);
  }

  // Counted only for a report that is really sent, so a mistyped name can
  // be put right straight away.
  s_ReportUser[client] = reporterUserId;
  s_ReportAt[client] = reportNow;
  SubmitReport(client, target, reason);
  return Plugin_Handled;
}

/**
 * Returns the matched client index, -1 for no match, -2 for ambiguous.
 */
int FindConnectedPlayerByName(const char[] input, int reporter) {
  int match = -1;
  int matches = 0;
  char clientName[MAX_NAME_LENGTH];
  for (int i = 1; i <= MaxClients; i++) {
    if (!IsAuthedPlayer(i) || i == reporter) {
      continue;
    }
    GetClientName(i, clientName, sizeof(clientName));
    if (StrEqual(clientName, input, false)) {
      return i;  // Exact match always wins.
    }
    if (StrContains(clientName, input, false) != -1) {
      match = i;
      matches++;
    }
  }
  if (matches == 0) {
    return -1;
  }
  if (matches > 1) {
    return -2;
  }
  return match;
}

/**
 * Records the report locally and forwards it to the external backend.
 *
 * Design choice (documented per Section 10): reports reuse the same remote
 * log transport as Elo reporting as an event of type "player_report" so the
 * backend only needs a single ingestion endpoint. The local log file is the
 * fallback/audit copy. Report contents are never broadcast to other players.
 */
// Reports on their way to the host, so the reporter can be told when one
// arrives: ref -> "<reporter userid>|<reported name>". A user id stays the
// same through a map change, so it is kept then; emptied if it ever grows
// past 200 (reports the host has not taken for a long time).
static StringMap s_ReportsOnTheirWay = null;
static int s_ReportCounter = 0;

/** Called by the result queue when the host has saved a player_report. */
void Reports_OnReportArrived(const char[] body) {
  if (s_ReportsOnTheirWay == null) {
    return;
  }
  char ref[64];
  if (!QueueRule_FindRef(body, ref, sizeof(ref))) {
    return;
  }
  char entry[MAX_NAME_LENGTH + 16];
  if (!s_ReportsOnTheirWay.GetString(ref, entry, sizeof(entry))) {
    return;
  }
  s_ReportsOnTheirWay.Remove(ref);
  int bar = FindCharInString(entry, '|');
  if (bar <= 0) {
    return;
  }
  entry[bar] = '\0';
  int reporter = GetClientOfUserId(StringToInt(entry));
  if (reporter > 0 && IsClientInGame(reporter) && !IsFakeClient(reporter)) {
    Csgop_Message(reporter, "Your report against {GREEN}%s{NORMAL} has reached staff.", entry[bar + 1]);
  }
}

/** The host refused a player_report, or it was given up after 7 days: forget who was waiting for it. */
void Reports_OnReportGivenUp(const char[] body) {
  char ref[64];
  if (s_ReportsOnTheirWay != null && QueueRule_FindRef(body, ref, sizeof(ref))) {
    s_ReportsOnTheirWay.Remove(ref);
  }
}

/** A map change: the list is only emptied if it has grown too long (the reports themselves are kept). */
void Reports_OnMapStart() {
  if (s_ReportsOnTheirWay != null && s_ReportsOnTheirWay.Size > 200) {
    s_ReportsOnTheirWay.Clear();
  }
}

// Sends a report to the host and notes it here.
void SubmitReport(int reporter, int target, const char[] reason) {
  char reporterAuth[AUTH_LENGTH] = "unknown";
  char targetAuth[AUTH_LENGTH] = "unknown";
  GetAuth(reporter, reporterAuth, sizeof(reporterAuth));
  GetAuth(target, targetAuth, sizeof(targetAuth));

  char reporterName[MAX_NAME_LENGTH], targetName[MAX_NAME_LENGTH];
  GetClientName(reporter, reporterName, sizeof(reporterName));
  GetClientName(target, targetName, sizeof(targetName));

  // Local audit log.
  char logPath[PLATFORM_MAX_PATH];
  BuildPath(Path_SM, logPath, sizeof(logPath), REPORTS_LOG_FILE);
  File log = OpenFile(logPath, "a");
  if (log != null) {
    char timeStamp[64];
    FormatTime(timeStamp, sizeof(timeStamp), "%Y-%m-%d %H:%M:%S", GetTime());
    log.WriteLine("[%s] match=%s reporter=%s(%s) reported=%s(%s) reason=%s",
                  timeStamp, g_MatchID, reporterName, reporterAuth, targetName, targetAuth, reason);
    delete log;
  }

  // Backend event (same schema family as the Elo payload).
  char escReporter[MAX_NAME_LENGTH * 2], escTarget[MAX_NAME_LENGTH * 2], escReason[512];
  JsonEscape(reporterName, escReporter, sizeof(escReporter));
  JsonEscape(targetName, escTarget, sizeof(escTarget));
  JsonEscape(reason, escReason, sizeof(escReason));
  // "ref" (23 Dec 2026): this report's own name, the same on every resend,
  // so the host can count it once. A host that does not know it ignores it.
  char ref[64];
  Format(ref, sizeof(ref), "%s-%d-%d-%d", reporterAuth, GetTime(), ++s_ReportCounter, GetURandomInt() & 0xFFFF);
  char details[1024];
  Format(details, sizeof(details),
         "\"reporter\": {\"steamid64\": \"%s\", \"name\": \"%s\"}, "
         ... "\"reported\": {\"steamid64\": \"%s\", \"name\": \"%s\"}, \"reason\": \"%s\", \"ref\": \"%s\"",
         reporterAuth, escReporter, targetAuth, escTarget, escReason, ref);
  bool kept = ResultQueue_WillKeep("player_report");
  if (kept) {
    if (s_ReportsOnTheirWay == null) {
      s_ReportsOnTheirWay = new StringMap();
    }
    char entry[MAX_NAME_LENGTH + 16];
    Format(entry, sizeof(entry), "%d|%s", GetClientUserId(reporter), targetName);
    s_ReportsOnTheirWay.SetString(ref, entry);
  }
  SendRemoteEvent("player_report", details);

  Call_StartForward(g_OnReportSubmitted);
  Call_PushCell(reporter);
  Call_PushString(targetAuth);
  Call_PushString(reason);
  Call_Finish();

  // Private confirmation only — never broadcast (Section 10).
  // 23 Dec 2026: "submitted" only where it is not sent on to staff at all
  // (no host set, or no web extension): there it is only in the local log.
  // Otherwise the player is told it is on its way, and told again when the
  // host has saved it (Reports_OnReportArrived), which may be a few seconds,
  // after the round, or longer if the host is down.
  if (kept) {
    Csgop_Message(reporter, "Your report against {GREEN}%s{NORMAL} is on its way to staff.", targetName);
  } else {
    Csgop_Message(reporter, "Your report against {GREEN}%s{NORMAL} has been submitted.", targetName);
  }
}
