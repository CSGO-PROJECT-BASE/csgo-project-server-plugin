/**
 * =============================================================================
 * Ghost Hunt — drops_send.sp
 *
 * The host works out the drops and gives them (23 Dec 2026). This server only
 * tells it who earned them, and shows the players what the host answers. It has
 * no account of its own and names no items.
 *
 * NEVER LOST, NEVER TWICE. Each report is written to a file of its own in
 * addons/sourcemod/data/csgo_project/ghosthunt_drops before it is sent. It
 * is sent again every minute, for 7 days and after any restart, until the host
 * says it has it. Its "claim" line stays the same, and the host gives each
 * player the drops of one claim once. A report the host cannot use, or one that
 * is 7 days old, keeps its file with .not_sent on the end.
 *
 *   POST <csgop_rewards_url>/v1/drops/match   after a match
 *   POST <csgop_rewards_url>/v1/drops/staff   sm_gh_givedrops
 *   POST <csgop_rewards_url>/v1/drops/check   sm_gh_drops_check and sm_gh_drops_test
 *
 * The answer: a P line for each player and a D line for each of their items,
 * as in the main plugin (its rewards_send.sp has the list of parts).
 * =============================================================================
 */

#define GD_WAITING_FOLDER "data/csgo_project/ghosthunt_drops"
#define GD_KEEP_SECONDS   604800   // 7 days

static StringMap s_Sending;    // file name -> when it was sent, while there is no answer yet

void GD_SendStart()
{
	s_Sending = new StringMap();
	CreateTimer(60.0, Timer_SendWaiting, _, TIMER_REPEAT);
}

/* ------------------------------------------------------------------ */
/* The report                                                          */
/* ------------------------------------------------------------------ */

void StartReport(char[] body, int len, const char[] claimKey, const char[] staff = "")
{
	ConVar hostport = FindConVar("hostport");
	Format(body, len, "kind=ghosthunt\nclaim=%s\nserver=port-%d\nat=%d\n", claimKey, hostport != null ? hostport.IntValue : 0, GetTime());
	if (staff[0] != '\0')
	{
		Format(body, len, "%sstaff=%s\n", body, staff);
	}
}

void AddPlayer(char[] body, int len, const char[] id, bool winner)
{
	char line[48];
	Format(line, sizeof(line), "P\t%s\t%s\t%d\n", id, winner ? "win" : "loss", RoleFor(id));
	StrCat(body, len, line);
}

static void WaitingPath(char[] path, int len, const char[] name)
{
	BuildPath(Path_SM, path, len, "%s%s%s", GD_WAITING_FOLDER, name[0] == '\0' ? "" : "/", name);
}

// Writes the report to its file, then sends it
void KeepAndSend(const char[] claimKey, const char[] body)
{
	char path[PLATFORM_MAX_PATH], temp[PLATFORM_MAX_PATH], name[80];
	BuildPath(Path_SM, path, sizeof(path), "data/csgo_project");
	int rights = FPERM_U_READ | FPERM_U_WRITE | FPERM_U_EXEC | FPERM_G_READ | FPERM_G_EXEC | FPERM_O_READ | FPERM_O_EXEC;
	CreateDirectory(path, rights);
	WaitingPath(path, sizeof(path), "");
	CreateDirectory(path, rights);

	strcopy(name, sizeof(name), claimKey);
	ReplaceString(name, sizeof(name), ":", "-");
	StrCat(name, sizeof(name), ".txt");
	WaitingPath(path, sizeof(path), name);
	Format(temp, sizeof(temp), "%s.new", path);
	File f = OpenFile(temp, "w");
	bool kept = f != null && f.WriteString(body, false);
	delete f;
	// A full disk can cut the file short without WriteString saying so
	if (!kept || FileSize(temp) != strlen(body) || !RenameFile(path, temp))
	{
		LogError("Ghost Hunt drops: this report could not be written to %s, so it is sent once only: %s", path, body);
	}
	SendReport(name, body);
}

// Tries reports again that could not be sent.
public Action Timer_SendWaiting(Handle timer)
{
	char path[PLATFORM_MAX_PATH], name[96], body[GD_REPORT_LEN], line[128];
	WaitingPath(path, sizeof(path), "");
	DirectoryListing files = OpenDirectory(path);
	if (files == null)
	{
		return Plugin_Continue;
	}
	FileType type;
	while (files.GetNext(name, sizeof(name), type))
	{
		int len = strlen(name);
		int sentAt = 0;
		if (type != FileType_File || len < 5 || !StrEqual(name[len - 4], ".txt")
			|| (s_Sending.GetValue(name, sentAt) && GetTime() - sentAt < 50))
		{
			continue;
		}
		WaitingPath(path, sizeof(path), name);
		File f = OpenFile(path, "r");
		if (f == null)
		{
			continue;
		}
		body[0] = '\0';
		while (f.ReadLine(line, sizeof(line)))
		{
			StrCat(body, sizeof(body), line);
		}
		delete f;
		char at[16];
		if (Field(body, "at", at, sizeof(at)) && GetTime() - StringToInt(at) > GD_KEEP_SECONDS)
		{
			GiveUp(name, "it did not reach the host in 7 days");
			continue;
		}
		SendReport(name, body);
	}
	delete files;
	return Plugin_Continue;
}

// Writes the scoreboard for the host.
public Action Cmd_Scoreboard(int args)
{
	if (FindPluginByFile("csgo_project.smx") != null)
	{
		return Plugin_Continue;
	}
	int waiting = 0, notSent = 0;
	char path[PLATFORM_MAX_PATH], name[96];
	WaitingPath(path, sizeof(path), "");
	DirectoryListing files = OpenDirectory(path);
	if (files != null)
	{
		FileType type;
		while (files.GetNext(name, sizeof(name), type))
		{
			int len = strlen(name);
			if (type != FileType_File || len < 9)
			{
				continue;
			}
			if (StrEqual(name[len - 4], ".txt"))
			{
				waiting++;
			}
			else if (StrEqual(name[len - 9], ".not_sent"))
			{
				notSent++;
			}
		}
		delete files;
	}
	PrintToServer("{\"players\":[],\"waiting\":%d,\"notSent\":%d}", waiting, notSent);
	return Plugin_Handled;
}

static void GiveUp(const char[] name, const char[] why)
{
	char path[PLATFORM_MAX_PATH], kept[PLATFORM_MAX_PATH];
	WaitingPath(path, sizeof(path), name);
	Format(kept, sizeof(kept), "%s.not_sent", path);
	RenameFile(kept, path);
	s_Sending.Remove(name);
	LogError("Ghost Hunt drops: %s, so these drops have to be given by hand: %s", why, kept);
}

// Makes a request to the host.
Handle DropsRequest(const char[] action, const char[] body)
{
	char base[256], url[320];
	Setting("csgop_rewards_url", base, sizeof(base));
	int n = strlen(base);
	while (n > 0 && base[n - 1] == '/')
	{
		base[--n] = '\0';
	}
	if (n == 0 || !HttpReady())
	{
		return null;
	}
	Format(url, sizeof(url), "%s/v1/drops/%s", base, action);
	Handle request = SteamWorks_CreateHTTPRequest(k_EHTTPMethodPOST, url);
	if (request != null)
	{
		SteamWorks_SetHTTPRequestRawPostBody(request, "text/plain", body, strlen(body));
		SteamWorks_SetHTTPRequestNetworkActivityTimeout(request, 10);
	}
	return request;
}

// Sends one report.
static void SendReport(const char[] name, const char[] body)
{
	Handle request = DropsRequest(strncmp(name, "staff-", 6) == 0 ? "staff" : "match", body);
	if (request == null)
	{
		return;   // its file is still there for the next try
	}
	DataPack pack = new DataPack();
	pack.WriteString(name);
	pack.WriteString(body);
	SteamWorks_SetHTTPRequestContextValue(request, pack);
	SteamWorks_SetHTTPCallbacks(request, GD_ReportDone);
	if (!SteamWorks_SendHTTPRequest(request))
	{
		delete pack;
		delete request;
		return;
	}
	s_Sending.SetValue(name, GetTime());
}

/* ------------------------------------------------------------------ */
/* The answer                                                          */
/* ------------------------------------------------------------------ */

// The host's answer: shows who got what.
public void GD_ReportDone(Handle request, bool failure, bool ok, EHTTPStatusCode status, DataPack pack)
{
	static char answer[98304];   // 64 players with 15 items each
	static int troubleAt;
	char name[96], body[GD_REPORT_LEN];
	pack.Reset();
	pack.ReadString(name, sizeof(name));
	pack.ReadString(body, sizeof(body));
	delete pack;
	answer[0] = '\0';
	if (!failure && ok && status == k_EHTTPStatusCode200OK)
	{
		ReadBody(request, answer, sizeof(answer));
	}
	delete request;
	s_Sending.Remove(name);

	char staffId[GD_AUTH_LEN];
	int staff = Field(body, "staff", staffId, sizeof(staffId)) ? ClientBySteam64(staffId) : -1;
	if (StrContains(answer, "ok=1") == 0)
	{
		char path[PLATFORM_MAX_PATH];
		WaitingPath(path, sizeof(path), name);
		DeleteFile(path);   // first: nothing below may ever stop it being noted
		int players = ShowAnswer(answer);
		LogMessage("Ghost Hunt drops: the host has the drops of %d player(s) (%s)", players, name);
		if (staff != -1)
		{
			PrintToChat(staff, "%sDrops were given to %d player(s), not counted towards the daily limit.", PREFIX, players);
		}
	}
	else if (StrContains(answer, "ok=0") == 0)
	{
		char why[192];
		Field(answer, "error", why, sizeof(why));
		if (staffId[0] == '\0')
		{
			GiveUp(name, why);
			return;
		}
		char path[PLATFORM_MAX_PATH];
		WaitingPath(path, sizeof(path), name);
		DeleteFile(path);
		LogError("Ghost Hunt drops: the host did not give the drops %s asked for: %s", staffId, why);
		if (staff != -1)
		{
			PrintToChat(staff, "%sNo drops were given. %s", PREFIX, why);
		}
	}
	else
	{
		char at[16];
		if (Field(body, "at", at, sizeof(at)) && GetTime() - StringToInt(at) < 45)
		{
			SayLater(body);   // the first try only
		}
		if (GetTime() - troubleAt > 1800)
		{
			troubleAt = GetTime();
			LogError("Ghost Hunt drops: the host did not take the report yet (HTTP %d). It is saved, and sent again every minute.", status);
		}
	}
}

// The host may be restarting: nobody is left wondering
static void SayLater(const char[] report)
{
	char line[128], parts[4][GD_AUTH_LEN];
	int at = 0;
	while ((at = NextLine(report, at, line, sizeof(line))) != -1)
	{
		if (strncmp(line, "P\t", 2) != 0 || ExplodeString(line, "\t", parts, sizeof(parts), sizeof(parts[])) < 4)
		{
			continue;
		}
		int client = ClientBySteam64(parts[1]);
		if (client != -1)
		{
			PrintToChat(client, " \x01[\x04Ghost Hunt drops\x01] Your drops are saved. They will be in your inventory a little later.");
		}
	}
}

int NextLine(const char[] text, int at, char[] line, int len)
{
	if (text[at] == '\0')
	{
		line[0] = '\0';
		return -1;
	}
	int o = 0;
	for (; text[at] != '\0' && text[at] != '\n'; at++)
	{
		if (o < len - 1)
		{
			line[o++] = text[at];
		}
	}
	line[o] = '\0';
	return text[at] == '\n' ? at + 1 : at;
}

// Shows each player what they got. Returns how many players there were.
static int ShowAnswer(const char[] answer)
{
	char line[256], parts[9][GD_NAME_LEN], id[GD_AUTH_LEN], persona[MAX_NAME_LENGTH];
	int client = -1, players = 0, at = 0;
	while ((at = NextLine(answer, at, line, sizeof(line))) != -1)
	{
		int count = ExplodeString(line, "\t", parts, sizeof(parts), sizeof(parts[]));
		if (StrEqual(parts[0], "P") && count >= 9)
		{
			players++;
			strcopy(id, sizeof(id), parts[1]);
			client = ClientBySteam64(id);
			strcopy(persona, sizeof(persona), id);
			if (client != -1)
			{
				GetClientName(client, persona, sizeof(persona));
			}
			int role = StringToInt(parts[3]);
			int limit = StringToInt(parts[8]);
			if (limit > 0)
			{
				s_ApiLimit = limit;
				s_ApiUsed.SetValue(id, StringToInt(parts[7]));
				TellLimit(id, StringToInt(parts[5]), StringToInt(parts[6]), StringToInt(parts[7]));
			}
			if (client != -1)
			{
				char rn[24];
				if (role > GD_ROLE_PLAYER)
				{
					RoleName(role, rn, sizeof(rn));
					StrCat(rn, sizeof(rn), " drops");
				}
				PrintToChat(client, " \x01[\x04Ghost Hunt drops\x01] \x09%s", role > GD_ROLE_PLAYER ? rn : "");
				if (StrEqual(parts[4], "waiting"))
				{
					PrintToChat(client, " \x01These are saved for you and will be in your inventory soon:");
				}
			}
		}
		else if (StrEqual(parts[0], "D") && count >= 6 && players > 0)
		{
			ShowDrop(client, persona, parts[1], StringToInt(parts[2]), StringToInt(parts[3]), StringToFloat(parts[4]), StringToInt(parts[5]));
		}
	}
	return players;
}

// One item: its line in the player's chat, and the message to everybody for a rare skin
static void ShowDrop(int client, const char[] persona, const char[] name, int type, int rarity, float wear, int cents)
{
	char wearName[24], price[32];
	int colour = RarityColour(rarity);
	WearName(wear, wearName, sizeof(wearName));
	bool priced = PriceText(cents, price, sizeof(price));
	if (client != -1)
	{
		if (type == GD_INV_SKIN)
		{
			PrintToChat(client, " \x04+\x01 %c%s\x01 (%s)%s%s", colour, name, wearName, priced ? " — \x06" : "", priced ? price : "");
		}
		else
		{
			PrintToChat(client, " \x04+\x01 %c%s\x01%s%s", colour, name, priced ? " — \x06" : "", priced ? price : "");
		}
	}
	int announceMin = SettingInt("csgop_rewards_announce_rarity", 4);
	if (type == GD_INV_SKIN && rarity >= announceMin && announceMin < 6)
	{
		if (priced)
		{
			PrintToChatAll(" \x04%s\x01 just got dropped a %c%s\x01 (%s) worth \x04%s\x01!", persona, colour, name, wearName, price);
		}
		else
		{
			PrintToChatAll(" \x04%s\x01 just got dropped a %c%s\x01 (%s)!", persona, colour, name, wearName);
		}
	}
}

// The chat colour of a rarity.
static int RarityColour(int rarity)
{
	static const int defaults[6] = { 0x08, 0x0B, 0x0C, 0x0E, 0x07, 0x02 };
	if (rarity < 0 || rarity > 5)
	{
		return 0x01;
	}
	char spec[64], parts[6][8];
	Setting("csgop_rewards_rarity_colors", spec, sizeof(spec), "08 0B 0C 0E 07 02");
	if (ExplodeString(spec, " ", parts, sizeof(parts), sizeof(parts[])) <= rarity)
	{
		return defaults[rarity];
	}
	TrimString(parts[rarity]);
	int value = StringToInt(parts[rarity][StrContains(parts[rarity], "0x", false) == 0 ? 2 : 0], 16);
	if (value < 0x01 || value > 0x10 || value == 0x0A || value == 0x0D)
	{
		return defaults[rarity];
	}
	return value;
}

void WearName(float wear, char[] out, int len)
{
	if (wear < 0.07)      strcopy(out, len, "Factory New");
	else if (wear < 0.15) strcopy(out, len, "Minimal Wear");
	else if (wear < 0.38) strcopy(out, len, "Field-Tested");
	else if (wear < 0.45) strcopy(out, len, "Well-Worn");
	else                  strcopy(out, len, "Battle-Scarred");
}

// Writes a price.
static bool PriceText(int cents, char[] out, int len)
{
	if (cents <= 0)
	{
		out[0] = '\0';
		return false;
	}
	char digits[16], grouped[24];
	IntToString(cents / 100, digits, sizeof(digits));
	int n = strlen(digits), o = 0;
	for (int i = 0; i < n && o < sizeof(grouped) - 2; i++)
	{
		if (i > 0 && (n - i) % 3 == 0)
		{
			grouped[o++] = ',';
		}
		grouped[o++] = digits[i];
	}
	grouped[o] = '\0';
	Format(out, len, "$%s.%02d", grouped, cents % 100);
	return true;
}
