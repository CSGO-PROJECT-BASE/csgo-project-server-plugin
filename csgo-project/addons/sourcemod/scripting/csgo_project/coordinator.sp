/**
 * =============================================================================
 * CS:GO Project — coordinator.sp
 *
 * The two messages to the matchmaking host about a match starting: "the server is
 * ready" and "the match failed to start".
 * =============================================================================
 */

/**
 * Tells the matchmaking coordinator this server is set up on the match map
 * (fire-and-forget GET to the ready_url from the match config). Harmless if
 * it fails or repeats - the coordinator's RCON poll remains as a fallback
 * and it ignores pushes for lobbies that are not waiting on the server.
 */
void NotifyCoordinatorServerReady() {
  if (strlen(g_ReadyUrl) == 0) {
    return;
  }
#if defined _SteamWorks_Included
  char currentMap[PLATFORM_MAX_PATH];
  GetCurrentMap(currentMap, sizeof(currentMap));
  char url[512];
  Format(url, sizeof(url), "%s%cmap=%s", g_ReadyUrl,
         StrContains(g_ReadyUrl, "?") >= 0 ? '&' : '?', currentMap);
  Handle request = Csgop_NewHttpRequest(k_EHTTPMethodGET, url);
  if (request == null) {
    LogError("[CS:GO Project] Failed to create server_ready HTTP request for %s", url);
    return;
  }
  SteamWorks_SetHTTPRequestNetworkActivityTimeout(request, 10);
  SteamWorks_SetHTTPCallbacks(request, ServerReadyRequestCallback);
  if (!Http_Send(request, "server_ready")) {
    return;
  }
  LogMessage("[CS:GO Project] Notified the coordinator that the server is ready on %s.", currentMap);
#else
  LogMessage("[CS:GO Project] ready_url is set but the SteamWorks extension is missing; " ...
             "the coordinator will fall back to RCON polling.");
#endif
}

#if defined _SteamWorks_Included
public void ServerReadyRequestCallback(Handle request, bool failure, bool requestSuccessful,
                                       EHTTPStatusCode statusCode) {
  if (failure || !requestSuccessful) {
    LogError("[CS:GO Project] server_ready push failed (status %d); the coordinator will " ...
             "confirm via RCON polling instead.", statusCode);
  }
  delete request;
}
#endif

/**
 * Tells the matchmaking coordinator the match failed to start (fire-and-forget
 * GET to the abort_url from the match config). Sent when the 5-minute connect
 * window expires without every player connecting: the coordinator tears the
 * lobby down so the players this server is about to kick are also dropped back
 * to idle in their launchers, instead of left on a dead CONNECT screen. Harmless
 * if it fails or the lobby is already gone.
 */
void NotifyCoordinatorMatchFailed(const char[] reasonParams) {
  if (strlen(g_AbortUrl) == 0) {
    return;
  }
  // 22 Dec 2026: the reason and numbers ride along on the same link, so the
  // host can record why (it ignores what it does not know yet). Only when
  // the whole link fits; otherwise the plain link, never a cut one.
  char url[256];
  strcopy(url, sizeof(url), g_AbortUrl);
  if (reasonParams[0] != '\0') {
    char longer[512];
    Format(longer, sizeof(longer), "%s%s%s", g_AbortUrl, StrContains(g_AbortUrl, "?") != -1 ? "&" : "?", reasonParams);
    if (strlen(longer) < sizeof(url) - 1) {
      strcopy(url, sizeof(url), longer);
    }
  }
#if defined _SteamWorks_Included
  // 26 Oct 2026: kept and tried again until the host answers, saved on the
  // server like the match results (resultqueue.sp, "Results that keep
  // trying"). Repeating it is harmless: the host cancels the lobby once and
  // answers a repeat with "unknown lobby", which ends the tries.
  if (ResultQueue_AddAbortCall(url)) {
    LogMessage("[CS:GO Project] Telling the coordinator that the match failed to start.");
    return;
  }
  Handle request = Csgop_NewHttpRequest(k_EHTTPMethodGET, url);
  if (request == null) {
    LogError("[CS:GO Project] Failed to create match_start_failed HTTP request for %s", g_AbortUrl);
    return;
  }
  SteamWorks_SetHTTPRequestNetworkActivityTimeout(request, 10);
  SteamWorks_SetHTTPCallbacks(request, MatchFailedRequestCallback);
  if (!Http_Send(request, "match_start_failed")) {
    return;
  }
  LogMessage("[CS:GO Project] Notified the coordinator that the match failed to start.");
#else
  LogMessage("[CS:GO Project] abort_url is set but the SteamWorks extension is missing; " ...
             "the coordinator was not told the match failed to start.");
#endif
}

#if defined _SteamWorks_Included
public void MatchFailedRequestCallback(Handle request, bool failure, bool requestSuccessful,
                                       EHTTPStatusCode statusCode) {
  if (failure || !requestSuccessful) {
    LogError("[CS:GO Project] match_start_failed push failed (status %d); the coordinator " ...
             "will clean the lobby up on its own timeout instead.", statusCode);
  }
  delete request;
}
#endif
