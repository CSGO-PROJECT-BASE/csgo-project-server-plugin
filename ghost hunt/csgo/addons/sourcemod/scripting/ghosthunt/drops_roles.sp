/**
 * =============================================================================
 * Ghost Hunt — drops_roles.sp
 *
 * Supporter roles and the daily drop limit: the look-up on the website, the
 * hand-made lists, and !drops.
 * =============================================================================
 */

/* ------------------------------------------------------------------ */
/* Roles and the daily limit                                          */
/* ------------------------------------------------------------------ */

// Reads a list of Steam ids from a file.
void LoadIdList(const char[] rel, ArrayList list)
{
	list.Clear();
	char path[PLATFORM_MAX_PATH];
	BuildPath(Path_SM, path, sizeof(path), rel);
	File f = OpenFile(path, "r");
	if (f == null)
	{
		return;
	}
	char line[128], id[GD_AUTH_LEN];
	while (f.ReadLine(line, sizeof(line)))
	{
		TrimString(line);
		if (line[0] == '\0' || line[0] == '/' || line[0] == '#')
		{
			continue;
		}
		if (ToSteam64(line, id, sizeof(id)))
		{
			list.PushString(id);
		}
	}
	delete f;
}

// 7656119... as is, STEAM_X:Y:Z, [U:1:Z] or U:1:Z (same as the main plugin)
static bool ToSteam64(const char[] input, char[] out, int len)
{
	if (strlen(input) >= 15 && strncmp(input, "7656", 4) == 0)
	{
		strcopy(out, len, input);
		return true;
	}
	int account = -1;
	char pieces[3][16];
	if (strncmp(input, "STEAM_", 6) == 0)
	{
		if (ExplodeString(input[6], ":", pieces, 3, 16) == 3)
		{
			account = StringToInt(pieces[2]) * 2 + StringToInt(pieces[1]);
		}
	}
	else
	{
		char temp[64];
		strcopy(temp, sizeof(temp), input);
		ReplaceString(temp, sizeof(temp), "[", "");
		ReplaceString(temp, sizeof(temp), "]", "");
		if (ExplodeString(temp, ":", pieces, 3, 16) == 3)
		{
			account = StringToInt(pieces[2]);
		}
	}
	if (account < 0)
	{
		return false;
	}
	// Split first, so big account numbers do not overflow
	int carry = account / 1000000000;
	int low = account % 1000000000 + 960265728;
	if (low >= 1000000000)
	{
		low -= 1000000000;
		carry++;
	}
	Format(out, len, "%d%09d", 76561197 + carry, low);
	return true;
}

int RoleFor(const char[] steam64)
{
	int role = GD_ROLE_PLAYER, apiRole;
	if (s_ApiRole.GetValue(steam64, apiRole) && apiRole > role)
	{
		role = apiRole;
	}
	if (s_SupporterAuths.FindString(steam64) != -1)
	{
		role = GD_ROLE_SUPPORTER;
	}
	else if (role < GD_ROLE_DONATOR && s_DonatorAuths.FindString(steam64) != -1)
	{
		role = GD_ROLE_DONATOR;
	}
	return role;
}

void RoleName(int role, char[] out, int len)
{
	strcopy(out, len, role == GD_ROLE_SUPPORTER ? "Supporter+" : (role == GD_ROLE_DONATOR ? "Supporter" : "Player"));
}

bool ApiConfigured()
{
	char url[16], token[16];
	Setting("csgop_drops_api_url", url, sizeof(url));
	Setting("csgop_drops_api_token", token, sizeof(token));
	return url[0] != '\0' && token[0] != '\0';
}

static int DailyLimit()
{
	return s_ApiLimit >= 0 ? s_ApiLimit : GD_DAILY_LIMIT;
}

// Reads one value out of an answer.
bool Field(const char[] body, const char[] key, char[] value, int len)
{
	char needle[40];
	Format(needle, sizeof(needle), "%s=", key);
	int pos = 0, total = strlen(body), keyLen = strlen(needle);
	while (pos < total)
	{
		if (strncmp(body[pos], needle, keyLen) == 0)
		{
			int o = 0, i = pos + keyLen;
			while (i < total && body[i] != '\n' && body[i] != '\r' && o < len - 1)
			{
				value[o++] = body[i++];
			}
			value[o] = '\0';
			return true;
		}
		while (pos < total && body[pos] != '\n')
		{
			pos++;
		}
		pos++;
	}
	value[0] = '\0';
	return false;
}

bool HttpReady()
{
	return GetExtensionFileStatus("SteamWorks.ext") == 1;
}

// Makes a request to the website.
Handle ApiRequest(EHTTPMethod method, const char[] path)
{
	if (!HttpReady())
	{
		return null;
	}
	char base[256], url[384], token[160], header[180];
	Setting("csgop_drops_api_url", base, sizeof(base));
	int n = strlen(base);
	while (n > 0 && base[n - 1] == '/')
	{
		base[--n] = '\0';
	}
	Format(url, sizeof(url), "%s%s", base, path);
	Handle request = SteamWorks_CreateHTTPRequest(method, url);
	if (request == null)
	{
		return null;
	}
	Setting("csgop_drops_api_token", token, sizeof(token));
	Format(header, sizeof(header), "Bearer %s", token);
	SteamWorks_SetHTTPRequestHeaderValue(request, "Authorization", header);
	SteamWorks_SetHTTPRequestNetworkActivityTimeout(request, 8);
	return request;
}

// Returns the answer's length. When that is len or more it did not fit, and body is empty.
int ReadBody(Handle request, char[] body, int len)
{
	int size = 0;
	body[0] = '\0';
	if (SteamWorks_GetHTTPResponseBodySize(request, size) && size > 0)
	{
		// Steam gives nothing at all for a buffer that is too small, not a part
		if (size >= len || !SteamWorks_GetHTTPResponseBodyData(request, body, size))
		{
			body[0] = '\0';
			return size;
		}
		body[size] = '\0';
	}
	return size;
}

bool GetSteam64(int client, char[] out, int len)
{
	return client > 0 && IsClientInGame(client) && !IsFakeClient(client)
		&& GetClientAuthId(client, AuthId_SteamID64, out, len, true);
}

int ClientBySteam64(const char[] steam64)
{
	char id[GD_AUTH_LEN];
	for (int i = 1; i <= MaxClients; i++)
	{
		if (GetSteam64(i, id, sizeof(id)) && StrEqual(id, steam64))
		{
			return i;
		}
	}
	return -1;
}

// When a player joins a Ghost Hunt map: ask the website for their role and today's count
void GD_OnPlayerReady(int client, int replyUserId = 0)
{
	char id[GD_AUTH_LEN];
	if (!GetSteam64(client, id, sizeof(id)))
	{
		return;
	}
	if (!ApiConfigured())
	{
		if (replyUserId != 0)
		{
			TellStatus(client, id);
		}
		return;
	}
	char path[64];
	Format(path, sizeof(path), "/game/player?steam=%s", id);
	Handle request = ApiRequest(k_EHTTPMethodGET, path);
	if (request == null)
	{
		return;
	}
	DataPack pack = new DataPack();
	pack.WriteString(id);
	pack.WriteCell(replyUserId);
	SteamWorks_SetHTTPRequestContextValue(request, pack);
	SteamWorks_SetHTTPCallbacks(request, GD_LookupDone);
	if (!SteamWorks_SendHTTPRequest(request))
	{
		delete pack;
		delete request;
	}
}

// The website's answer about a player's membership.
public void GD_LookupDone(Handle request, bool failure, bool ok, EHTTPStatusCode status, DataPack pack)
{
	char id[GD_AUTH_LEN];
	pack.Reset();
	pack.ReadString(id, sizeof(id));
	int replyUserId = pack.ReadCell();
	delete pack;

	char body[512], value[32];
	bool good = !failure && ok && status == k_EHTTPStatusCode200OK;
	if (good)
	{
		ReadBody(request, body, sizeof(body));
		good = Field(body, "ok", value, sizeof(value)) && StrEqual(value, "1");
	}
	delete request;
	if (good)
	{
		if (Field(body, "role", value, sizeof(value)))
		{
			s_ApiRole.SetValue(id, StrEqual(value, "supporter", false) ? GD_ROLE_SUPPORTER
				: (StrEqual(value, "donator", false) ? GD_ROLE_DONATOR : GD_ROLE_PLAYER));
		}
		if (Field(body, "used", value, sizeof(value)))
		{
			s_ApiUsed.SetValue(id, StringToInt(value));
		}
		if (Field(body, "limit", value, sizeof(value)))
		{
			s_ApiLimit = StringToInt(value);
		}
	}
	if (replyUserId != 0)
	{
		int client = GetClientOfUserId(replyUserId);
		if (client > 0 && IsClientInGame(client))
		{
			TellStatus(client, id);
		}
	}
}

static void TellStatus(int client, const char[] id)
{
	char role[16];
	RoleName(RoleFor(id), role, sizeof(role));
	int used = 0;
	s_ApiUsed.GetValue(id, used);
	int limit = DailyLimit();
	PrintToChat(client, " \x01[\x04Drops\x01] Role: \x09%s\x01. Drops today: \x04%d\x01 of \x04%d\x01 (cases, souvenirs and capsules from every mode - skins don't count). Resets at midnight UK time.",
		role, used > limit ? limit : used, limit);
}

static int   s_DropsCmdUser[MAXPLAYERS + 1];
static float s_DropsCmdAt[MAXPLAYERS + 1];

// Command !drops: your membership and drops of today.
public Action Cmd_GhDrops(int client, int args)
{
	if (!g_bActive)
	{
		return Plugin_Continue;   // the main plugin answers on normal maps
	}
	if (client <= 0)
	{
		return Plugin_Handled;
	}
	// One look-up per player every 20 seconds, as in the main plugin, so it
	// cannot be used to flood the website
	int userId = GetClientUserId(client);
	float now = GetEngineTime();
	if (s_DropsCmdUser[client] == userId && now - s_DropsCmdAt[client] < 20.0)
	{
		ReplyToCommand(client, "[Ghost Hunt] You have just asked. Try !drops again in a few seconds.");
		return Plugin_Handled;
	}
	s_DropsCmdUser[client] = userId;
	s_DropsCmdAt[client] = now;
	GD_OnPlayerReady(client, userId);
	return Plugin_Handled;
}

void TellLimit(const char[] id, int allowed, int requested, int usedAfter)
{
	int client = ClientBySteam64(id);
	if (client == -1 || allowed >= requested)
	{
		return;
	}
	if (allowed == 0)
	{
		PrintToChat(client, " \x01[\x04Drops\x01] Daily drop limit reached (%d of %d) - no cases this match, skins still drop. Back at midnight UK time.", usedAfter, DailyLimit());
	}
	else
	{
		PrintToChat(client, " \x01[\x04Drops\x01] Daily drop limit reached: you got %d of this match's %d drops (%d of %d today). Back at midnight UK time.", allowed, requested, usedAfter, DailyLimit());
	}
}
