/**
 * =============================================================================
 * Ghost Hunt drops (24 October 2026)
 *
 * The main CS:GO Project plugin is switched off on Ghost Hunt maps, so its
 * end of match drops never happened here. This gives the same drops at the
 * end of a counted Ghost Hunt match, through the same host and website:
 *
 *  - THE HOST works them out and gives them (23 Dec 2026, launcher:
 *    src/match_drops.cpp): cases and souvenir packages as in a normal match,
 *    as many skins as in a normal match, but only the Halloween finishes in
 *    launcher\host_data\match_drops\ghosthunt_skins.txt, with a chance of
 *    1 / price. the owner decided on 19 Dec 2026 that Ghost Hunt keeps its own
 *    skin list, and that one player never gets the same skin twice in a match.
 *  - Who counts as a winner: a player who survived at least one round as a
 *    hunter (the owner, 19 Dec 2026: one round is enough, it is a hard mode).
 *    Everyone else gets the loss drops.
 *  - A player must have been there for csgop_gh_drops_min_share of the counted
 *    rounds (half, unless changed). A round they were away from keyboard in
 *    does not count at all (afk.sp).
 *
 * The host address is read from the main plugin's settings: its live settings
 * when it is loaded, otherwise the lines in cfg/sourcemod/csgo_project.cfg
 * (then cfg/server.cfg). Nothing has to be set twice. How a report reaches the
 * host, and why no drop is lost or given twice, is in drops_send.sp.
 * =============================================================================
 */

#define GD_ROLE_PLAYER    0
#define GD_ROLE_DONATOR   1   // shown to players as "Supporter"
#define GD_ROLE_SUPPORTER 2   // shown to players as "Supporter+"

#define GD_NAME_LEN       96
#define GD_REPORT_LEN     4096  // one report, room for all its players
#define GD_REPORT_PLAYERS 64    // the most the host takes in one report
#define GD_AUTH_LEN       32

#define GD_INV_SKIN       0
#define GD_DAILY_LIMIT    40  // what !drops shows until the website or the host has said

#define GD_DONATORS_FILE    "configs/csgo_project/donators.cfg"
#define GD_SUPPORTERS_FILE  "configs/csgo_project/supporters.cfg"

ConVar cvDrops, cvDropsMinShare;

static StringMap s_Settings;          // lines read from the main plugin's cfg files
ArrayList s_DonatorAuths;
ArrayList s_SupporterAuths;
StringMap s_ApiRole;
StringMap s_ApiUsed;
int       s_ApiLimit = -1;
StringMap s_RoundsPresent;     // steam64 -> counted rounds they were there for
StringMap s_Won;               // steam64 -> survived a round as a hunter
int       s_RoundsTotal;

// Sets up the drops.
void GD_OnPluginStart()
{
	cvDrops         = CreateConVar("csgop_gh_drops", "1", "1 gives end of match drops in Ghost Hunt (as many as a normal match, Halloween skins only)", _, true, 0.0, true, 1.0);
	CreateConVar("csgop_gh_skin_exponent", "1.0", "UNUSED: the host has the chance of every skin");
	cvDropsMinShare = CreateConVar("csgop_gh_drops_min_share", "0.5", "Share of the counted rounds a player must have been there for to get drops", _, true, 0.0, true, 1.0);

	s_Settings = new StringMap();
	s_DonatorAuths   = new ArrayList(ByteCountToCells(GD_AUTH_LEN));
	s_SupporterAuths = new ArrayList(ByteCountToCells(GD_AUTH_LEN));
	s_ApiRole   = new StringMap();
	s_ApiUsed   = new StringMap();
	s_RoundsPresent = new StringMap();
	s_Won           = new StringMap();

	GD_SendStart();

	RegServerCmd("sm_cs_scoreboard", Cmd_Scoreboard, "For the launcher's Live servers page: drops that wait or were kept");
	RegAdminCmd("sm_gh_drops_check", Cmd_DropsCheck, ADMFLAG_CHANGEMAP, "Ghost Hunt: shows whether drops are set up, and the chance of every skin");
	RegAdminCmd("sm_gh_givedrops", Cmd_GiveDrops, ADMFLAG_CHANGEMAP, "sm_gh_givedrops <name|@all> <win|loss> - asks the host for Ghost Hunt drops now (needs your own right to give items; not counted towards the daily limit)");
	RegAdminCmd("sm_gh_drops_test", Cmd_DropsTest, ADMFLAG_CHANGEMAP, "Ghost Hunt: rolls (does not give) drops for you, to see what they look like");
	RegConsoleCmd("sm_drops", Cmd_GhDrops, "Shows your membership and how many drops you have had today");
}

// Called from OnConfigsExecuted while Ghost Hunt is on for this map
void GD_OnConfigsExecuted()
{
	LoadMainSettings();
	Afk_LoadSettings();
	LoadIdList(GD_DONATORS_FILE, s_DonatorAuths);
	LoadIdList(GD_SUPPORTERS_FILE, s_SupporterAuths);
	// Players who finished joining before Ghost Hunt switched on for this map
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i) && !IsFakeClient(i) && IsClientAuthorized(i))
		{
			GD_OnPlayerReady(i);
		}
	}
}

void GD_OnMatchReset()
{
	s_RoundsPresent.Clear();
	s_Won.Clear();
	s_RoundsTotal = 0;
}

/* ------------------------------------------------------------------ */
/* The main plugin's settings                                          */
/* ------------------------------------------------------------------ */

void LoadMainSettings()
{
	s_Settings.Clear();
	ReadCfgInto("cfg/server.cfg");
	ReadCfgInto("cfg/sourcemod/csgo_project.cfg");   // read last, so it wins
}

// Reads the settings file.
static void ReadCfgInto(const char[] path)
{
	File f = OpenFile(path, "r");
	if (f == null)
	{
		return;
	}
	char line[512], name[64], value[448];
	while (f.ReadLine(line, sizeof(line)))
	{
		TrimString(line);
		if (strncmp(line, "cont_", 5) != 0)
		{
			continue;
		}
		int split = FindCharInString(line, ' ');
		int tab = FindCharInString(line, '\t');
		if (split == -1 || (tab != -1 && tab < split))
		{
			split = tab;
		}
		if (split <= 0 || split >= sizeof(name))
		{
			continue;
		}
		strcopy(name, split + 1, line);
		strcopy(value, sizeof(value), line[split + 1]);
		// Anything after a // comment that is outside the quotes is dropped
		TrimString(value);
		if (value[0] == '"')
		{
			int end = FindCharInString(value[1], '"');
			if (end != -1)
			{
				value[end + 1] = '\0';
			}
			strcopy(value, sizeof(value), value[1]);
		}
		else
		{
			// Like the game: the rest of the line, up to a // comment
			int comment = StrContains(value, "//");
			if (comment != -1)
			{
				value[comment] = '\0';
			}
			ReplaceString(value, sizeof(value), "\t", " ");
			TrimString(value);
		}
		s_Settings.SetString(name, value);
	}
	delete f;
}

// The main plugin's live value when it is loaded and set, else its cfg line, else the default
void Setting(const char[] name, char[] out, int len, const char[] def = "")
{
	ConVar cv = FindConVar(name);
	if (cv != null)
	{
		cv.GetString(out, len);
		if (out[0] != '\0')
		{
			return;
		}
	}
	if (!s_Settings.GetString(name, out, len) || out[0] == '\0')
	{
		strcopy(out, len, def);
	}
}

int SettingInt(const char[] name, int def)
{
	char text[32], d[32];
	IntToString(def, d, sizeof(d));
	Setting(name, text, sizeof(text), d);
	return StringToInt(text);
}
