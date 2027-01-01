/**
 * =============================================================================
 * Ghost Hunt — mapvote.sp
 *
 * The vote for the next map, and loading it.
 * =============================================================================
 */

// Ghost Hunt maps that can be played next: on the server, and not this one
ArrayList NextMapChoices()
{
	char current[PLATFORM_MAX_PATH], map[PLATFORM_MAX_PATH];
	CurrentMapName(current, sizeof(current));
	ArrayList options = new ArrayList(ByteCountToCells(PLATFORM_MAX_PATH));
	for (int i = 0; i < g_hMaps.Length; i++)
	{
		g_hMaps.GetString(i, map, sizeof(map));
		if (!StrEqual(map, current) && IsMapValid(map))
		{
			options.PushString(map);
		}
	}
	return options;
}

// A name people recognise, for the vote and chat
void NiceMapName(const char[] map, char[] out, int len)
{
	if      (StrEqual(map, "de_mirage"))                  strcopy(out, len, "Mirage");
	else if (StrEqual(map, "de_inferno"))                 strcopy(out, len, "Inferno");
	else if (StrEqual(map, "de_overpass"))                strcopy(out, len, "Overpass");
	else if (StrEqual(map, "de_cache"))                   strcopy(out, len, "Cache");
	else if (StrEqual(map, "de_vertigo"))                 strcopy(out, len, "Vertigo");
	else if (StrEqual(map, "de_dust2_halloween_new_v2"))  strcopy(out, len, "Dust 2 Halloween");
	else if (StrEqual(map, "de_nuke_halloween"))          strcopy(out, len, "Nuke Halloween");
	else if (StrEqual(map, "cs_deadhouse"))               strcopy(out, len, "Deadhouse");
	else if (StrEqual(map, "cs_helloween_mansion"))       strcopy(out, len, "Halloween Mansion");
	else                                                  strcopy(out, len, map);
}

// Starts the vote for the next map.
void StartMapVote()
{
	ArrayList options = NextMapChoices();
	g_sNextMap[0] = '\0';
	g_bMapVoteStarted = true;
	if (options.Length == 0)
	{
		delete options;
		return;
	}

	// Fallback if nobody votes: a random one of them
	options.GetString(GetRandomInt(0, options.Length - 1), g_sNextMap, sizeof(g_sNextMap));

	int offer = cvVoteMaps.IntValue;
	if (offer < 2 || options.Length < 2 || IsVoteInProgress())
	{
		delete options;
		return;
	}
	if (offer > options.Length)
	{
		offer = options.Length;
	}
	options.Sort(Sort_Random, Sort_String);

	Menu menu = new Menu(MapVoteHandler, MENU_ACTIONS_DEFAULT);
	menu.SetTitle("Vote for the next Ghost Hunt map");
	char map[PLATFORM_MAX_PATH], nice[64];
	for (int i = 0; i < offer; i++)
	{
		options.GetString(i, map, sizeof(map));
		NiceMapName(map, nice, sizeof(nice));
		menu.AddItem(map, nice);
	}
	menu.ExitButton = false;
	delete options;

	if (g_bMatchOver)
	{
		PrintToChatAll("%sVote for the next map! Press the number next to the map you want.", PREFIX);
	}
	else
	{
		PrintToChatAll("%sLast round coming up. Vote for the next map! Press the number next to the map you want.", PREFIX);
	}
	menu.DisplayVoteToAll(cvVoteSeconds.IntValue);
}

// Counts the votes.
public int MapVoteHandler(Menu menu, MenuAction action, int param1, int param2)
{
	if (action == MenuAction_End)
	{
		delete menu;
	}
	else if (action == MenuAction_VoteEnd)
	{
		char map[PLATFORM_MAX_PATH], nice[64];
		int votes, total;
		menu.GetItem(param1, map, sizeof(map), _, nice, sizeof(nice));
		GetMenuVoteInfo(param2, votes, total);
		strcopy(g_sNextMap, sizeof(g_sNextMap), map);
		PrintToChatAll("%sNext map: \x10%s\x01 (%d of %d vote%s).", PREFIX, nice, votes, total, total == 1 ? "" : "s");
	}
	else if (action == MenuAction_VoteCancel)
	{
		char nice[64];
		NiceMapName(g_sNextMap, nice, sizeof(nice));
		PrintToChatAll("%sNobody voted, so the next map is \x10%s\x01.", PREFIX, nice);
	}
	return 0;
}

public Action Timer_NextMap(Handle timer)
{
	if (g_sNextMap[0] == '\0' || !IsMapValid(g_sNextMap))
	{
		ArrayList options = NextMapChoices();
		if (options.Length > 0)
		{
			options.GetString(GetRandomInt(0, options.Length - 1), g_sNextMap, sizeof(g_sNextMap));
		}
		delete options;
	}
	if (g_sNextMap[0] != '\0')
	{
		ForceChangeLevel(g_sNextMap, "Ghost Hunt next map");
	}
	return Plugin_Stop;
}
