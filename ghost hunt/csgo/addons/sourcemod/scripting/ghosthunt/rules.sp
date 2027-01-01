/**
 * =============================================================================
 * Ghost Hunt — rules.sp
 *
 * The server settings the mode changes, and putting them back when the map ends.
 * =============================================================================
 */

/* ------------------------------------------------------------------ */
/* Server settings (put back at map end)                               */
/* ------------------------------------------------------------------ */

// Sets a server setting and keeps it that way.
void ForceCvar(const char[] name, const char[] value)
{
	ConVar cv = FindConVar(name);
	if (cv == null)
	{
		return;
	}
	char old[256];
	cv.GetString(old, sizeof(old));
	char seen[4];
	// Warmup stays off: putting it back at map end would start the next Ghost Hunt map in warmup
	bool keep = StrEqual(name, "mp_do_warmup_period") || StrEqual(name, "mp_warmuptime");
	if (!keep && !g_hSavedCvars.GetString(name, seen, sizeof(seen)))
	{
		g_hSavedCvars.SetString(name, old);
	}
	if (!StrEqual(old, value))
	{
		cv.SetString(value, true, false);
	}
}

void RestoreCvars()
{
	StringMapSnapshot snap = g_hSavedCvars.Snapshot();
	char name[128], value[256];
	for (int i = 0; i < snap.Length; i++)
	{
		snap.GetKey(i, name, sizeof(name));
		g_hSavedCvars.GetString(name, value, sizeof(value));
		ConVar cv = FindConVar(name);
		if (cv != null)
		{
			cv.SetString(value, true, false);
		}
	}
	delete snap;
	g_hSavedCvars.Clear();
}

void ApplyRules()
{
	char num[16];

	// Without this the game resets every player's see-through level each frame,
	// so ghosts would always look solid
	ForceCvar("sv_disable_immunity_alpha", "1");

	// Team damage off, no names on hover or over heads
	ForceCvar("mp_friendlyfire", "0");
	// Dead players can only watch their own team
	ForceCvar("mp_forcecamera", "1");

	// All chat: everyone sees everyone's chat, ghosts and hunters, alive or dead.
	// Team chat (the u key) still only goes to your own team.
	ForceCvar("sv_allchat", "1");
	ForceCvar("sv_deadtalk", "1");
	ForceCvar("sv_talk_enemy_dead", "1");
	ForceCvar("sv_talk_enemy_living", "1");
	if (cvAllVoice.BoolValue)
	{
		// Same for voice
		ForceCvar("sv_alltalk", "1");
		ForceCvar("sv_full_alltalk", "1");
		ForceCvar("sv_spec_hear", "1");
	}
	ForceCvar("mp_teammates_are_enemies", "0");
	ForceCvar("mp_playerid", "2");
	ForceCvar("sv_teamid_overhead_always_prohibit", "1");
	ForceCvar("sv_show_team_equipment_prohibit", "1");

	// No bomb, no kits, we decide who wins
	ForceCvar("mp_ignore_round_win_conditions", "1");
	ForceCvar("mp_give_player_c4", "0");
	ForceCvar("mp_hostages_max", "0");
	ForceCvar("mp_defuser_allocation", "0");
	ForceCvar("mp_death_drop_defuser", "0");

	// Teams are picked by the plugin
	ForceCvar("mp_autoteambalance", "0");
	ForceCvar("mp_limitteams", "0");
	ForceCvar("mp_respawn_on_death_t", "0");
	ForceCvar("mp_respawn_on_death_ct", "0");

	// Fewer things lying about, no map weapons
	ForceCvar("mp_death_drop_gun", "0");
	ForceCvar("mp_death_drop_grenade", "0");
	ForceCvar("mp_weapons_allow_map_placed", "0");
	ForceCvar("mp_t_default_secondary", "");
	// The game's own "swap in the default knife" step at respawn can loop forever
	// on this build and freeze the server, so the plugin hands out knives itself.
	ForceCvar("mp_ct_default_melee", "");
	ForceCvar("mp_t_default_melee", "");

	// Hunters can only buy pistols and the SSG 08 (Scout). Everything else is
	// greyed out in the buy menu, by item number:
	// rifles 7 8 9 10 11 13 16 38 39 60, SMGs 17 19 23 24 26 33 34,
	// shotguns 25 27 29 35, heavy 14 28, Zeus 31, grenades 43 to 48, defuse kit 55
	ForceCvar("mp_items_prohibited", "7,8,9,10,11,13,14,16,17,19,23,24,25,26,27,28,29,31,33,34,35,38,39,43,44,45,46,47,48,55,60");
	ForceCvar("mp_buy_allow_grenades", "0");
	// Buy anywhere on the map, for the first 25 seconds of each round
	ForceCvar("mp_buy_anywhere", "1");

	// Money and buying
	ForceCvar("mp_startmoney", "16000");
	ForceCvar("mp_maxmoney", "16000");
	ForceCvar("mp_afterroundmoney", "16000");
	ForceCvar("mp_free_armor", "2");
	ForceCvar("mp_buytime", "25");

	// Round and match length
	cvRoundMinutes.GetString(num, sizeof(num));
	ForceCvar("mp_roundtime", num);
	ForceCvar("mp_roundtime_defuse", num);
	ForceCvar("mp_roundtime_hostage", num);
	ForceCvar("mp_freezetime", "6");
	ForceCvar("mp_round_restart_delay", "5");
	ForceCvar("mp_halftime", "0");
	ForceCvar("mp_match_can_clinch", "0");
	ForceCvar("mp_timelimit", "0");
	ForceCvar("mp_maxrounds", "999");
	ForceCvar("mp_winlimit", "0");
	ForceCvar("mp_endmatch_votenextmap", "0");   // the plugin runs its own map vote
	// Time on the end of match scoreboard, long enough for the map vote
	char restart[8];
	IntToString(cvVoteSeconds.IntValue + 10, restart, sizeof(restart));
	ForceCvar("mp_match_restart_delay", restart);

	// No warmup, always playing
	ForceCvar("mp_do_warmup_period", "0");
	ForceCvar("mp_warmuptime", "0");
	if (cvBots.IntValue > 0)
	{
		char bots[8];
		cvBots.GetString(bots, sizeof(bots));
		ForceCvar("bot_quota_mode", "fill");
		ForceCvar("bot_quota", bots);
		ForceCvar("bot_join_after_player", "0");
		ForceCvar("bot_chatter", "off");
	}
	else
	{
		ForceCvar("bot_quota", "0");
	}

	// Random spawns like deathmatch (the plugin does it itself on maps without deathmatch spawns)
	ForceCvar("mp_randomspawn", g_bHasDmSpawns ? "1" : "0");
	ForceCvar("mp_randomspawn_los", "1");

	// Open server, up to the player cap
	cvMaxPlayers.GetString(num, sizeof(num));
	ForceCvar("sv_visiblemaxplayers", num);

	// Scoreboard names
	ForceCvar("mp_teamname_1", "HUNTERS");
	ForceCvar("mp_teamname_2", "GHOSTS");
}
