/**
 * =============================================================================
 * CS:GO Project — public include for third-party plugins.
 *
 * Mirrors the role of get5.inc in the original get5 architecture: exposes the
 * match state enum, team enum, tier enum and a set of forwards that other
 * SourceMod plugins can hook (this is the same dual "HTTP remote log + native
 * forwards" pattern get5_apistats/get5_mysqlstats rely on).
 * =============================================================================
 */

#if defined _csgo_project_included_
#endinput
#endif
#define _csgo_project_included_

/**
 * Match state machine. Identical in structure to get5's:
 * none -> pre_veto -> veto -> warmup -> knife -> waiting_for_knife_decision
 *      -> going_live -> live -> (pending_restore) -> post_game
 *
 * Wingman matches replace the two knife states with a single coin flip state:
 * none -> pre_veto -> veto -> warmup -> coin_flip -> going_live -> live ...
 */
enum ContState {
  ContState_None = 0,                          // No match is loaded.
  ContState_PreVeto = 1,                       // Warmup, waiting to start the veto.
  ContState_Veto = 2,                          // Captains are banning maps.
  ContState_Warmup = 3,                        // Warmup, waiting for players to ready up.
  ContState_KnifeRound = 4,                    // Knife round in progress.
  ContState_WaitingForKnifeRoundDecision = 5,  // Waiting on winning captain's !stay / !swap.
  ContState_GoingLive = 6,                     // Restarts before the match goes live.
  ContState_Live = 7,                          // Match is live.
  ContState_PendingRestore = 8,                // A round backup is being restored.
  ContState_PostGame = 9,                      // Map/series is over, waiting for cleanup.
  ContState_CoinFlip = 10,                     // Wingman: flipping for starting sides.
};

/**
 * The game mode a match is played under. Chosen by the launcher/host and sent
 * to the server in the match config's "mode" key; the server never picks it
 * on its own. See csgo_project/gamemode.sp for the rules of each mode.
 */
enum ContMode {
  ContMode_Competitive = 0,  // 5v5, first to 16 of 30, knife round for sides.
  ContMode_Wingman = 1,      // 2v2, first to 9 of 16, coin flip for sides.
};

/**
 * Match team identity (NOT a CS team - sides swap at halftime/knife).
 */
enum ContTeam {
  ContTeam_1 = 0,
  ContTeam_2 = 1,
  ContTeam_Spec = 2,
  ContTeam_None = 3,
  ContTeam_Count = 4,
};

/**
 * CS:GO Project permission tiers.
 */
enum ContTier {
  ContTier_Player = 0,     // Standard competitor.
  ContTier_Captain = 1,    // One per team: side votes, timeouts, limited match commands.
  ContTier_Moderator = 2,  // Full match admin powers; always whitelisted (spectator).
};

/**
 * Fired whenever the match state machine changes state.
 */
forward void Csgop_OnGameStateChanged(ContState oldState, ContState newState);

/**
 * Fired when a match config has been loaded and the series begins.
 */
forward void Csgop_OnSeriesInit(const char[] matchId);

/**
 * Fired when the knife round side decision has been made.
 */
forward void Csgop_OnKnifeRoundWon(ContTeam winner, bool swappedSides);

/**
 * Fired when a Wingman coin flip has decided the starting sides. ctTeam is
 * the match team that starts on Counter-Terrorists.
 */
forward void Csgop_OnCoinFlip(ContTeam ctTeam);

/**
 * Fired when a single map of the series finishes.
 */
forward void Csgop_OnMapResult(const char[] map, ContTeam mapWinner, int team1Score,
                              int team2Score, int mapNumber);

/**
 * Fired when the whole series is decided. Hook this for Elo processing in
 * another plugin instead of (or in addition to) the HTTP remote log.
 */
forward void Csgop_OnSeriesResult(ContTeam seriesWinner, int team1MapScore, int team2MapScore);

/**
 * Fired when a player submits an in-game report via !report.
 */
forward void Csgop_OnReportSubmitted(int reporter, const char[] reportedAuth, const char[] reason);

/**
 * Fired when the GOTV demo of a map has been stopped/saved.
 */
forward void Csgop_OnDemoFinished(const char[] filename);

/**
 * Fired when the match is paused (tactical timeout or technical pause).
 */
forward void Csgop_OnMatchPaused(ContTeam pausingTeam, bool technical);

/**
 * Fired when the match is unpaused.
 */
forward void Csgop_OnMatchUnpaused(ContTeam unpausingTeam);
