/**
 * =============================================================================
 * CS:GO Project — eloresults.sp
 *
 * Rating (Elo) results: building the map result and the series result that go to
 * the host, and the [ELO] and [Placements] chat messages from its answer.
 * Sending is in reporting.sp and resultqueue.sp.
 * =============================================================================
 */

#if defined _SteamWorks_Included
/**
 * Completion callback for map_elo_result POSTs: reads the Elo service's
 * response and announces every player's post-match rating in chat.
 */
public void EloEventRequestCallback(Handle request, bool failure, bool requestSuccessful,
                                    EHTTPStatusCode statusCode) {
  if (failure || !requestSuccessful || statusCode != k_EHTTPStatusCode200OK) {
    char url[512];
    g_RemoteLogURLCvar.GetString(url, sizeof(url));
    LogError("[CS:GO Project] Elo result POST to %s failed (HTTP status %d%s); no [ELO] chat message.",
             url, statusCode,
             (statusCode == k_EHTTPStatusCodeInvalid) ? " — host unreachable: check URL scheme/host/port and that the coordinator is running" : "");
    delete request;
    return;
  }
  int size;
  if (SteamWorks_GetHTTPResponseBodySize(request, size) && size > 0 && size < 16384) {
    char[] body = new char[size + 1];
    if (SteamWorks_GetHTTPResponseBodyData(request, body, size)) {
      body[size] = '\0';
      AnnounceEloResults(body);
    }
  }
  delete request;
}

/**
 * Parses the Elo service response —
 *   {"ok":true,"players":[{"steamId":"7656...","delta":-22,"ratingAfter":1543}]}
 * — and sends every connected match player their new rating:
 *   [ELO] Current Rating: 1542 (+28)
 * Rating in white; the delta green when positive, red when negative and
 * grey when zero (engine chat colour codes).
 */
/**
 * Reads the integer value of `key` located within body[from..regionEnd), or
 * returns `defval` when the key does not appear in that region. Bounding the
 * search to a single player's object means optional per-player fields (which
 * may be absent) never get mis-read from a later player's object. StringToInt
 * copes with an optional leading '-' and stops at the first non-digit.
 */
static int ExtractIntField(const char[] body, int from, int regionEnd,
                           const char[] key, int defval) {
  int rel = StrContains(body[from], key);
  if (rel == -1) {
    return defval;
  }
  int valPos = from + rel + strlen(key);
  if (valPos >= regionEnd) {
    return defval;  // The key belongs to a later player object.
  }
  while (body[valPos] == ' ') {
    valPos++;
  }
  return StringToInt(body[valPos]);
}

/**
 * Parses the Elo service response and messages every connected match player.
 *
 * Ranked players (the default) see their rating + delta:
 *   [ELO] Current Rating: 1542 (+28)
 *
 * Players still in their placement matches DO NOT see any Elo change. Instead
 * they are shown how many placement matches they have completed:
 *   [Placements] Placement match 3 of 10 complete.
 * A player is considered "in placements" when the response includes a
 * "placementsPlayed" field for them and it is below the required total
 * ("placementsRequired" in the response, or csgop_placement_matches as a
 * fallback). When that field is absent the player is treated as ranked.
 *
 * Expected response shape (fields beyond steamId are optional per player):
 *   {"ok":true,"players":[
 *     {"steamId":"7656...","delta":-22,"ratingAfter":1543},
 *     {"steamId":"7656...","placementsPlayed":3,"placementsRequired":10}
 *   ]}
 */
void AnnounceEloResults(const char[] body) {
  // 7 Oct 2026: the answer to a result that was sent a second time. The host
  // had the first copy after all, changed nothing, and has no ratings to
  // show. That is not a refusal.
  if (StrContains(body, "\"alreadyProcessed\":true") != -1 || StrContains(body, "\"alreadyProcessed\": true") != -1) {
    LogMessage("[CS:GO Project] The host already had this map's result; nothing changed a second time.");
    return;
  }
  int playersPos = StrContains(body, "\"players\"");
  if (StrContains(body, "\"ok\":true") == -1 || playersPos == -1) {
    LogError("[CS:GO Project] Elo backend rejected the result: %s", body);
    return;
  }

  // Only the host decides whether a map was rated. The host rates Wingman on
  // its own ladder (player_elo_wingman), so the per-player [ELO] lines below
  // are shown for it. Team matches (the Major) move nobody's rating (host change
  // of 29 Sep 2026): the host answers with "mode":"league" and the single line
  // below is shown instead. (29 Sep 2026: the other developer's
  // copy said "unrated" for every Wingman and league match whatever the host
  // did, which would have hidden real Wingman rating changes.)
  if (StrContains(body, "\"mode\":\"league\"") != -1) {
    Csgop_MessageToAll("This match is {GREEN}unrated{NORMAL}: nobody's rating changed.");
    return;
  }

  int bodyLen = strlen(body);
  int cursor = playersPos;
  for (;;) {
    int rel = StrContains(body[cursor], "\"steamId\":\"");
    if (rel == -1) {
      break;
    }
    int authStart = cursor + rel + 11;  // strlen("\"steamId\":\"")

    // This player's object ends where the next player's steamId begins (or at
    // the end of the body), so optional fields are matched within THIS player.
    int nextRel = StrContains(body[authStart], "\"steamId\":\"");
    int regionEnd = (nextRel == -1) ? bodyLen : authStart + nextRel;

    char auth[AUTH_LENGTH];
    int a = 0;
    int p = authStart;
    while (body[p] != '\0' && body[p] != '"' && a < sizeof(auth) - 1) {
      auth[a++] = body[p++];
    }
    auth[a] = '\0';

    int client = FindClientByAuth(auth);
    if (client != -1) {
      int placementsPlayed = ExtractIntField(body, authStart, regionEnd, "\"placementsPlayed\":", -1);
      if (placementsPlayed >= 0) {
        // Placement match: hide the rating and the delta entirely.
        int required = ExtractIntField(body, authStart, regionEnd, "\"placementsRequired\":", -1);
        if (required < 0) {
          required = g_PlacementMatchesCvar.IntValue;
        }
        if (placementsPlayed < required) {
          PrintToChat(client, " \x01[Placements] Placement match \x04%d\x01 of \x04%d\x01 complete.",
                      placementsPlayed, required);
        } else {
          // Placements just finished: reveal the starting rating if provided.
          int startRating = ExtractIntField(body, authStart, regionEnd, "\"ratingAfter\":", -1);
          if (startRating >= 0) {
            PrintToChat(client, " \x01[Placements] Placements complete! Starting rating: \x04%d\x01.",
                        startRating);
          } else {
            PrintToChat(client, " \x01[Placements] Placements complete!");
          }
        }
      } else {
        // Ranked result: rating + delta as before.
        int rating = ExtractIntField(body, authStart, regionEnd, "\"ratingAfter\":", -1);
        int delta = ExtractIntField(body, authStart, regionEnd, "\"delta\":", 0);
        if (rating >= 0) {
          if (delta > 0) {
            PrintToChat(client, " \x01[ELO] Current Rating: %d (\x04+%d\x01)", rating, delta);
          } else if (delta < 0) {
            PrintToChat(client, " \x01[ELO] Current Rating: %d (\x07%d\x01)", rating, delta);
          } else {
            PrintToChat(client, " \x01[ELO] Current Rating: %d (\x08+0\x01)", rating);
          }
        }
      }
    }

    if (nextRel == -1) {
      break;
    }
    cursor = regionEnd;
  }
}
#endif

// ---------------------------------------------------------------------------
// Section 8: Elo backend reporting
// ---------------------------------------------------------------------------

/**
 * Reports the final match result to the external Elo backend.
 *
 * Transport: the same remote-log POST (csgop_remote_log_url). The payload
 * below is the documented schema; the HTTP call works end-to-end today —
 * only the receiving backend is a placeholder.
 *
 * // TODO: point at CS:GO Project Elo API endpoint (set csgop_remote_log_url,
 * // or split Elo traffic onto its own URL/ConVar here if the backend prefers).
 *
 * Payload schema ("event": "series_result"):
 * {
 *   "event": "series_result",
 *   "matchid": "<match id>",
 *   "map": "<last map>",
 *   "timestamp": <epoch>,
 *   "winner": "team1"|"team2"|"none",
 *   "forfeit": true|false,
 *   "team1": { "name": "...", "series_score": <maps won> },
 *   "team2": { "name": "...", "series_score": <maps won> },
 *   "players": [
 *     { "steamid64": "...", "name": "...", "team": "team1"|"team2",
 *       "kills": K, "deaths": D, "assists": A, "damage": DMG }, ...
 *   ]
 * }
 */
void ReportMatchToEloBackend(ContTeam seriesWinner, bool forfeit) {
  char winner[8];
  if (seriesWinner == ContTeam_1) {
    winner = "team1";
  } else if (seriesWinner == ContTeam_2) {
    winner = "team2";
  } else {
    winner = "none";
  }

  char t1[128], t2[128];
  JsonEscape(g_TeamNames[TEAM1], t1, sizeof(t1));
  JsonEscape(g_TeamNames[TEAM2], t2, sizeof(t2));

  char players[4096];
  BuildPlayerStatsJson(players, sizeof(players));

  char details[8192];
  Format(details, sizeof(details),
         "\"winner\": \"%s\", \"forfeit\": %s, "
         ... "\"team1\": {\"name\": \"%s\", \"series_score\": %d}, "
         ... "\"team2\": {\"name\": \"%s\", \"series_score\": %d}, "
         ... "\"players\": [%s]",
         winner, forfeit ? "true" : "false",
         t1, g_TeamSeriesScore[TEAM1], t2, g_TeamSeriesScore[TEAM2], players);
  SendRemoteEvent("series_result", details);
}

/**
 * Section 8b: per-map Elo payload, consumed by the coordinator's skill-rating
 * backend (POST <coordinator>/v1/elo/event — point csgop_remote_log_url at it).
 * Fired once per completed map, and once for a forfeit at the score the map
 * was abandoned at, BEFORE the per-map stats are cleared. One Elo update per
 * map of a series (map_number disambiguates Bo3/Bo5 reports).
 *
 * Extends the common event fields (matchid, map, timestamp) with:
 *   "winner": "team1"|"team2"|"none", "forfeit": bool, "map_number": N,
 *   "team1_score": rounds, "team2_score": rounds,
 *   "players": [ { ...stats..., "disconnected": bool }, ... ]
 * where "disconnected" = the roster player was not connected at map end.
 */
void ReportMapEloResult(int score1, int score2, ContTeam mapWinner, bool forfeit) {
  char winner[8];
  if (mapWinner == ContTeam_1) {
    winner = "team1";
  } else if (mapWinner == ContTeam_2) {
    winner = "team2";
  } else {
    winner = "none";
  }

  char players[4096];
  BuildPlayerStatsJson(players, sizeof(players));

  char details[6144];
  Format(details, sizeof(details),
         "\"winner\": \"%s\", \"forfeit\": %s, \"map_number\": %d, "
         ... "\"team1_score\": %d, \"team2_score\": %d, \"players\": [%s]",
         winner, forfeit ? "true" : "false", g_MapNumber, score1, score2, players);
  SendRemoteEvent("map_elo_result", details);
}

/**
 * Builds the JSON array body of per-player stat objects for both teams.
 * "disconnected" reflects whether the roster player is connected right now
 * (i.e. at map/series end when these payloads are built).
 */
void BuildPlayerStatsJson(char[] buffer, int maxlen) {
  buffer[0] = '\0';
  bool first = true;
  for (int teamIndex = TEAM1; teamIndex <= TEAM2; teamIndex++) {
    for (int i = 0; i < g_TeamAuths[teamIndex].Length; i++) {
      char auth[AUTH_LENGTH];
      g_TeamAuths[teamIndex].GetString(i, auth, sizeof(auth));

      int stats[STAT_FIELDS];
      g_PlayerStats.GetArray(auth, stats, STAT_FIELDS);

      char playerName[MAX_NAME_LENGTH] = "";
      g_PlayerNames.GetString(auth, playerName, sizeof(playerName));
      char escapedName[MAX_NAME_LENGTH * 2];
      JsonEscape(playerName, escapedName, sizeof(escapedName));

      char entry[512];
      Format(entry, sizeof(entry),
             "%s{\"steamid64\": \"%s\", \"name\": \"%s\", \"team\": \"team%d\", "
             ... "\"kills\": %d, \"deaths\": %d, \"assists\": %d, \"damage\": %d, "
             ... "\"headshots\": %d, \"mvps\": %d, "
             ... "\"disconnected\": %s, \"abandoned\": %s}",
             first ? "" : ", ", auth, escapedName, teamIndex + 1,
             stats[STAT_KILLS], stats[STAT_DEATHS], stats[STAT_ASSISTS], stats[STAT_DAMAGE],
             stats[STAT_HEADSHOTS], stats[STAT_MVPS],
             (IsRosterAuthConnected(auth) || LastRound_IsExcused(auth)) ? "false" : "true",
             (IsAuthBanned(auth) && !LastRound_IsExcused(auth)) ? "true" : "false");
      StrCat(buffer, maxlen, entry);
      first = false;
    }
  }
}

/**
 * True when any connected, authed client matches the given SteamID64.
 */
bool IsRosterAuthConnected(const char[] auth) {
  return FindClientByAuth(auth) != -1;
}
