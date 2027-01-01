/**
 * =============================================================================
 * Ghost Hunt — drops_admin.sp
 *
 * Admin commands for drops.
 * =============================================================================
 */

/* ------------------------------------------------------------------ */
/* Admin commands                                                      */
/* ------------------------------------------------------------------ */

// Both ask the host, which answers what can drop and one example, and gives nothing
public Action Cmd_DropsCheck(int client, int args)
{
	LoadMainSettings();
	char url[256];
	Setting("csgop_rewards_url", url, sizeof(url));
	ReplyToCommand(client, "[Ghost Hunt] Drops are %s. SteamWorks: %s. csgop_rewards_url: %s", cvDrops.BoolValue ? "on" : "off (csgop_gh_drops 0)",
		HttpReady() ? "loaded" : "NOT loaded", url[0] == '\0' ? "NOT SET" : url);
	AskHost(client, true);
	return Plugin_Handled;
}

public Action Cmd_DropsTest(int client, int args)
{
	LoadMainSettings();
	AskHost(client, false);
	return Plugin_Handled;
}

// Asks the host about drops, for an admin.
static void AskHost(int client, bool chances)
{
	char id[GD_AUTH_LEN], body[256];
	if (!GetSteam64(client, id, sizeof(id)))
	{
		id = "76561197960265729";   // nobody: the server console asked
	}
	StartReport(body, sizeof(body), "check");
	AddPlayer(body, sizeof(body), id, true);
	Handle request = DropsRequest("check", body);
	if (request == null)
	{
		ReplyToCommand(client, "[Ghost Hunt] The host could not be asked.");
		return;
	}
	DataPack pack = new DataPack();
	pack.WriteCell(client > 0 ? GetClientUserId(client) : 0);
	pack.WriteCell(chances);
	SteamWorks_SetHTTPRequestContextValue(request, pack);
	SteamWorks_SetHTTPCallbacks(request, GD_CheckDone);
	if (!SteamWorks_SendHTTPRequest(request))
	{
		delete pack;
		delete request;
	}
}

static void Tell(int client, const char[] text)
{
	PrintToServer("%s", text);
	if (client > 0)
	{
		PrintToConsole(client, "%s", text);
	}
}

// The host's answer to that.
public void GD_CheckDone(Handle request, bool failure, bool ok, EHTTPStatusCode status, DataPack pack)
{
	pack.Reset();
	int client = GetClientOfUserId(pack.ReadCell());
	bool chances = pack.ReadCell() != 0;
	delete pack;
	static char answer[16384];
	answer[0] = '\0';
	int size = 0;
	if (!failure && ok && status == k_EHTTPStatusCode200OK)
	{
		size = ReadBody(request, answer, sizeof(answer));
	}
	delete request;
	char text[256], pools[160], waiting[16], parts[6][GD_NAME_LEN], wear[24];
	if (size >= sizeof(answer))
	{
		Format(text, sizeof(text), "[Ghost Hunt] The host answered, but its answer is too long to read here (%d characters). This does not mean that drops are off.", size);
		Tell(client, text);
		return;
	}
	if (StrContains(answer, "ok=1") != 0)
	{
		Field(answer, "error", pools, sizeof(pools));
		Format(text, sizeof(text), "[Ghost Hunt] The host cannot give drops now (HTTP %d%s). %s", status,
			view_as<int>(status) == 404 ? ", it is an older one" : (view_as<int>(status) == 403 ? ", it does not know this server's address" : ""), pools);
		Tell(client, text);
		return;
	}
	Field(answer, "pools", pools, sizeof(pools));
	Field(answer, "waiting", waiting, sizeof(waiting));
	Format(text, sizeof(text), "[Ghost Hunt] The host can give drops: %s. Drops waiting to be given: %s. %s", pools, waiting,
		chances ? "The chance of each skin, per skin dropped:" : "An example for a winner (nothing is given):");
	Tell(client, text);
	if (client > 0)
	{
		PrintToChat(client, "%sThe host can give drops. The rest is in your console.", PREFIX);
	}
	char line[256];
	int at = 0;
	while ((at = NextLine(answer, at, line, sizeof(line))) != -1)
	{
		int count = ExplodeString(line, "\t", parts, sizeof(parts), sizeof(parts[]));
		if (chances && StrEqual(parts[0], "C") && count >= 3)
		{
			Format(text, sizeof(text), "    %s: 1 in %s", parts[1], parts[2]);
			Tell(client, text);
		}
		else if (!chances && StrEqual(parts[0], "D") && count >= 6)
		{
			WearName(StringToFloat(parts[4]), wear, sizeof(wear));
			bool skin = StringToInt(parts[2]) == GD_INV_SKIN;
			Format(text, sizeof(text), "  + %s%s%s%s", parts[1], skin ? " (" : "", skin ? wear : "", skin ? ")" : "");
			Tell(client, text);
		}
	}
}

// Hand-made drops, like the main plugin's csgop_givedrops: for each player's
// membership, without the daily limit. The host checks the right to give items
// of whoever typed it, so it has to be a player on the server.
public Action Cmd_GiveDrops(int client, int args)
{
	if (args < 2)
	{
		ReplyToCommand(client, "[Ghost Hunt] Usage: sm_gh_givedrops <name|@all> <win|loss>");
		return Plugin_Handled;
	}
	char target[64], mode[16];
	GetCmdArg(1, target, sizeof(target));
	GetCmdArg(2, mode, sizeof(mode));
	bool winner;
	if (StrEqual(mode, "win", false))
	{
		winner = true;
	}
	else if (StrEqual(mode, "loss", false))
	{
		winner = false;
	}
	else
	{
		ReplyToCommand(client, "[Ghost Hunt] The second word must be win or loss.");
		return Plugin_Handled;
	}
	LoadMainSettings();
	if (!DropsReady(client))
	{
		return Plugin_Handled;
	}

	char staff[GD_AUTH_LEN];
	if (!GetSteam64(client, staff, sizeof(staff)))
	{
		ReplyToCommand(client, "[Ghost Hunt] Type sm_gh_givedrops in the game, not in the server console: the host checks your own right to give items.");
		return Plugin_Handled;
	}

	int targets[MAXPLAYERS];
	char label[MAX_TARGET_LENGTH];
	bool ml;
	int found = ProcessTargetString(target, client, targets, MAXPLAYERS, COMMAND_FILTER_NO_BOTS, label, sizeof(label), ml);
	if (found <= 0)
	{
		ReplyToTargetError(client, found);
		return Plugin_Handled;
	}
	char claimKey[64], body[GD_REPORT_LEN], id[GD_AUTH_LEN];
	ConVar hostport = FindConVar("hostport");
	Format(claimKey, sizeof(claimKey), "staff:gh-%d:%d:%d", hostport != null ? hostport.IntValue : 0, GetTime(), GetURandomInt() % 1000000);
	StartReport(body, sizeof(body), claimKey, staff);
	int asked = 0;
	for (int i = 0; i < found && asked < GD_REPORT_PLAYERS; i++)
	{
		if (GetSteam64(targets[i], id, sizeof(id)))
		{
			AddPlayer(body, sizeof(body), id, winner);
			asked++;
		}
	}
	if (asked == 0)
	{
		ReplyToCommand(client, "[Ghost Hunt] There is nobody to give drops to.");
		return Plugin_Handled;
	}
	KeepAndSend(claimKey, body);
	ReplyToCommand(client, "[Ghost Hunt] Asked the host to give %s drops to %d player(s). Its answer comes in chat.", winner ? "win" : "loss", asked);
	LogAction(client, -1, "\"%L\" asked for Ghost Hunt %s drops for %s (%d player(s))", client, winner ? "win" : "loss", label, asked);
	return Plugin_Handled;
}
