/**
 * =============================================================================
 * CS:GO Project — reporting.sp
 *
 * The event/reporting layer, mirroring get5's dual pattern:
 *  1. HTTP: every match event is POSTed as JSON to csgop_remote_log_url with
 *     an optional auth header (csgop_remote_log_header_key/value). Requires
 *     the SteamWorks extension; without it, events are appended to
 *     logs/csgo_project_events.log so nothing is lost.
 *  2. Forwards: native SourcePawn forwards (include/csgo_project.inc) so
 *     other server plugins can consume the same events directly.
 *
 * The parts that used to be in this file:
 *  - resultqueue.sp: results and drops that keep trying until they arrive.
 *  - eloresults.sp: ReportMatchToEloBackend() and the [ELO] chat messages.
 *  - playerreports.sp: the !report / .report player report system.
 * =============================================================================
 */

#define EVENTS_LOG_FILE "logs/csgo_project_events.log"

// Kept open across events: opening/closing the log on the game thread for
// every event caused disk-bound frame spikes. Closed in OnPluginEnd.
File s_EventLogFile = null;

void CloseEventLogFile() {
  if (s_EventLogFile != null) {
    delete s_EventLogFile;
    s_EventLogFile = null;
  }
}

/**
 * Sends a JSON event to the configured remote log URL (and always to the
 * local event log). `details` is a pre-escaped JSON fragment of extra fields,
 * e.g. "\"winner\": \"team1\"" — may be empty.
 */
void SendRemoteEvent(const char[] eventName, const char[] details) {
  char payload[8192];
  char escapedMatchId[128];
  JsonEscape(g_MatchID, escapedMatchId, sizeof(escapedMatchId));

  char mapName[PLATFORM_MAX_PATH];
  GetCurrentMap(mapName, sizeof(mapName));
  char escapedMap[128];
  JsonEscape(mapName, escapedMap, sizeof(escapedMap));

  // The mode rides along on every event so the coordinator never has to
  // guess which ruleset a match was played under.
  char modeName[32];
  GetGameModeName(g_MatchMode, modeName, sizeof(modeName));

  // "team_match": 1 marks a League match, so the host can tell a
  // league map from an ordinary one. A host that does not know the field
  // simply ignores it.
  Format(payload, sizeof(payload),
         "{\"event\": \"%s\", \"matchid\": \"%s\", \"mode\": \"%s\", \"team_match\": %d, \"map\": \"%s\", \"timestamp\": %d%s%s}",
         eventName, escapedMatchId, modeName, g_LeagueMatch ? 1 : 0, escapedMap, GetTime(),
         (strlen(details) > 0) ? ", " : "", details);

  // Always keep a local copy of the event stream.
  if (s_EventLogFile == null) {
    char logPath[PLATFORM_MAX_PATH];
    BuildPath(Path_SM, logPath, sizeof(logPath), EVENTS_LOG_FILE);
    s_EventLogFile = OpenFile(logPath, "a");
  }
  if (s_EventLogFile != null) {
    s_EventLogFile.WriteLine("%s", payload);
    s_EventLogFile.Flush();
  }

  char url[512];
  g_RemoteLogURLCvar.GetString(url, sizeof(url));
  if (strlen(url) == 0) {
    if (StrEqual(eventName, "map_elo_result")) {
      LogError("[CS:GO Project] csgop_remote_log_url is empty — the Elo result was NOT sent to the "
               ... "backend (no rating update, no [ELO] chat message). Point it at "
               ... "http://<coordinator>:<port>/v1/elo/event.");
    }
    return;
  }
  // The Elo service answers map_elo_result with each player's new rating and
  // delta; that response drives the post-match [ELO] chat message.
  bool isElo = StrEqual(eventName, "map_elo_result");
#if defined _SteamWorks_Included
  // 7 Oct 2026: the results that must not be lost are kept and sent again
  // if the host does not answer; since 26 Oct 2026 they are saved to a file
  // too, and a few more reports are kept the same way (see "Results that
  // keep trying" and ResultQueue_KindForEvent).
  // Only kept when the SteamWorks extension is loaded: without it nothing
  // could ever be sent, and the waiting count would hold restarts back for
  // nothing. The event is in the local log either way.
  int keepKind = Http_Available() ? ResultQueue_KindForEvent(eventName) : -1;
  if (keepKind != -1) {
    int slot = ResultQueue_Add(keepKind, payload, eventName);
    if (slot >= 0) {
      // A !report or "recording finished" made mid-round goes when the
      // round is over (resultqueue.sp, light entries).
      if (ResultQueue_SendNow(slot)) {
        ResultQueue_SendEvent(slot);
      }
      return;
    }
    if (slot == -2) {
      return;  // saved in the file; sent from there once there is room
    }
  }
#endif
  PostJsonToUrl(url, payload, isElo);
}

/**
 * HTTP POST helper. This is the working end-to-end transport (Section 8):
 * only the receiving backend is a placeholder, configured via
 * csgop_remote_log_url. When wantEloResponse is set, the response body is
 * parsed for per-player Elo results (see AnnounceEloResults).
 */
void PostJsonToUrl(const char[] url, const char[] payload, bool wantEloResponse = false) {
#if defined _SteamWorks_Included
  Handle request = Csgop_NewHttpRequest(k_EHTTPMethodPOST, url);
  if (request == null) {
    // Without SteamWorks, Csgop_NewHttpRequest has said so once already and
    // the event is in the local log: not repeated for every event.
    if (Http_Available()) {
      LogError("[CS:GO Project] Failed to create HTTP POST request for %s", url);
    }
    return;
  }
  SteamWorks_SetHTTPRequestRawPostBody(request, "application/json", payload, strlen(payload));

  char headerKey[128], headerValue[256];
  g_RemoteLogHeaderKeyCvar.GetString(headerKey, sizeof(headerKey));
  g_RemoteLogHeaderValueCvar.GetString(headerValue, sizeof(headerValue));
  if (strlen(headerKey) > 0 && strlen(headerValue) > 0) {
    SteamWorks_SetHTTPRequestHeaderValue(request, headerKey, headerValue);
  }

  SteamWorks_SetHTTPRequestNetworkActivityTimeout(request, 10);
  if (wantEloResponse) {
    SteamWorks_SetHTTPCallbacks(request, EloEventRequestCallback);
  } else {
    SteamWorks_SetHTTPCallbacks(request, RemoteLogRequestCallback);
  }
  Http_Send(request, wantEloResponse ? "map_elo_result" : "match event");
#else
  // Header cvars are consumed in the SteamWorks path above; touch them here
  // so builds without the extension stay warning-free.
  char headerKey[128];
  g_RemoteLogHeaderKeyCvar.GetString(headerKey, sizeof(headerKey));
  g_RemoteLogHeaderValueCvar.GetString(headerKey, sizeof(headerKey));
  LogMessage("[CS:GO Project] SteamWorks extension not loaded; event for %s logged locally only (%d bytes).",
             url, strlen(payload));
#endif
}

#if defined _SteamWorks_Included
public void RemoteLogRequestCallback(Handle request, bool failure, bool requestSuccessful,
                                     EHTTPStatusCode statusCode) {
  if (failure || !requestSuccessful) {
    LogError("[CS:GO Project] Remote log POST failed (HTTP status %d)", statusCode);
  }
  delete request;
}
#endif
