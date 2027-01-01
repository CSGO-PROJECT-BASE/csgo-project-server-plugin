/**
 * =============================================================================
 * CS:GO Project — rewards_send.sp
 *
 * Match drops are worked out and given by the host (23 Dec 2026). This server
 * only says who earned them, and shows the players what the host answers. It
 * has no account of its own and names no items.
 *
 * The report is kept and sent again like a match result (resultqueue.sp) until
 * the host has it, so a drop is never lost, and the host gives each player a
 * match's drops once however many copies arrive.
 *
 *   POST <csgop_rewards_url>/v1/drops/match   after a match
 *   POST <csgop_rewards_url>/v1/drops/staff   csgop_givedrops
 *   POST <csgop_rewards_url>/v1/drops/check   csgop_rewards_test, gives nothing
 *
 * The answer has a line for each player and one for each of their items, with
 * tabs between the parts:
 *   P  steam id, win or loss, role, given|waiting|before, allowed, asked for,
 *      drops today, daily limit (0 = not counted)
 *   D  item, type, rarity, wear, price in cents
 * =============================================================================
 */

/** The address a report goes to, "" while csgop_rewards_url is not set. */
void Rewards_ReportUrl(const char[] action, char[] url, int maxlen) {
  char base[256];
  g_RewardsUrlCvar.GetString(base, sizeof(base));
  int len = strlen(base);
  while (len > 0 && base[len - 1] == '/') {
    base[--len] = '\0';
  }
  if (strncmp(base, "http://", 7) != 0 && strncmp(base, "https://", 8) != 0) {
    url[0] = '\0';  // not set (yet)
    return;
  }
  Format(url, maxlen, "%s/v1/drops/%s", base, action);
}

/** The first lines of a report. `claimKey` is the same on every resend: the host goes by it. */
void Rewards_StartReport(char[] body, int maxlen, const char[] claimKey, const char[] staffAuth = "") {
  ConVar hostport = FindConVar("hostport");
  Format(body, maxlen, "kind=match\nclaim=%s\nserver=port-%d\nat=%d\n", claimKey,
         hostport != null ? hostport.IntValue : 0, GetTime());
  if (staffAuth[0] != '\0') {
    Format(body, maxlen, "%sstaff=%s\n", body, staffAuth);
  }
}

void Rewards_AddPlayer(char[] body, int maxlen, const char[] auth, bool winner) {
  char line[48];
  Format(line, sizeof(line), "P\t%s\t%s\t%d\n", auth, winner ? "win" : "loss", RoleForAuth(auth));
  StrCat(body, maxlen, line);
}

/** Keeps the report until the host has it, and sends it. */
void Rewards_SendReport(const char[] action, const char[] body) {
  int slot = ResultQueue_Add(RESULT_KIND_DROPS, body, StrEqual(action, "staff") ? "staff drops" : "match drops", action);
  if (slot >= 0) {
    ResultQueue_SendEvent(slot);
  } else if (slot == -1) {
    // The waiting list is full and its file could not be written.
    LogError("[CS:GO Project] Rewards: these drops could not be kept, give them by hand: %s", body);
  }
}

/** One line of the host's answer. Returns where the next one starts, -1 after the last. */
static int NextLine(const char[] text, int at, char[] line, int maxlen) {
  if (text[at] == '\0') {
    line[0] = '\0';
    return -1;
  }
  int out = 0;
  while (text[at] != '\0' && text[at] != '\n') {
    if (out < maxlen - 1) {
      line[out++] = text[at];
    }
    at++;
  }
  line[out] = '\0';
  return text[at] == '\n' ? at + 1 : at;
}

/** The staff member who typed csgop_givedrops, or -1 when they have left. */
static int StaffOfReport(const char[] report) {
  char auth[AUTH_LENGTH];
  return GetResponseField(report, "staff", auth, sizeof(auth)) ? FindClientByAuth(auth) : -1;
}

/** The host did not answer the first try (it may be restarting): nobody is left wondering. */
void Rewards_SayLater(const char[] report) {
  char line[96];
  char parts[4][AUTH_LENGTH];
  int staff = StaffOfReport(report);
  if (staff != -1) {
    PrintToChat(staff, " \x01[\x04Rewards\x01] The host is not answering yet. These drops are saved and given later.");
  }
  int at = 0;
  while ((at = NextLine(report, at, line, sizeof(line))) != -1) {
    if (strncmp(line, "P\t", 2) != 0 || ExplodeString(line, "\t", parts, sizeof(parts), sizeof(parts[])) < 4) {
      continue;
    }
    int client = FindClientByAuth(parts[1]);
    if (client != -1) {
      PrintToChat(client, " \x01[\x04Rewards\x01] Your drops are saved. They will be in your inventory a little later.");
    }
  }
}

/** The host could not use the report: said to the staff member who asked. */
void Rewards_ReportRefused(const char[] report, const char[] answer) {
  char why[192];
  if (!GetResponseField(answer, "error", why, sizeof(why))) {
    strcopy(why, sizeof(why), "no reason given");
  }
  LogError("[CS:GO Project] Rewards: the host did not take a drops report: %s", why);
  int staff = StaffOfReport(report);
  if (staff != -1) {
    PrintToChat(staff, " \x01[\x04Rewards\x01] No drops were given. %s", why);
  }
}

/** The host has the report: shows each player what they got. */
void Rewards_ShowAnswer(const char[] report, const char[] answer) {
  char line[256];
  char parts[9][REWARD_ITEM_NAME_LENGTH];
  char auth[AUTH_LENGTH] = "";
  char persona[MAX_NAME_LENGTH];
  int client = -1;
  int players = 0;
  int waiting = 0;
  int at = 0;
  while ((at = NextLine(answer, at, line, sizeof(line))) != -1) {
    if (strncmp(line, "P\t", 2) == 0) {
      if (ExplodeString(line, "\t", parts, sizeof(parts), sizeof(parts[])) < 9) {
        client = -1;
        auth[0] = '\0';
        continue;
      }
      strcopy(auth, sizeof(auth), parts[1]);
      client = FindClientByAuth(auth);
      if (client != -1) {
        GetClientName(client, persona, sizeof(persona));
        SanitizePersona(persona, sizeof(persona));
      } else {
        strcopy(persona, sizeof(persona), auth);
      }
      int role = StringToInt(parts[3]);
      bool later = StrEqual(parts[4], "waiting");
      int allowed = StringToInt(parts[5]);
      int asked = StringToInt(parts[6]);
      int used = StringToInt(parts[7]);
      int limit = StringToInt(parts[8]);
      players++;
      if (later) {
        waiting++;
      }
      if (limit > 0) {
        s_ApiUsed.SetValue(auth, used);
        s_ApiLimit = limit;
        if (!StrEqual(parts[4], "before")) {
          TellLimit(auth, allowed, asked, used);
        }
      }
      if (client != -1 && !StrEqual(parts[4], "before")) {
        if (role > ROLE_PLAYER) {
          char roleName[16];
          RoleDisplayName(role, roleName, sizeof(roleName));
          PrintToChat(client, " \x01[\x04Rewards\x01] \x09%s drops", roleName);
        } else {
          PrintToChat(client, " \x01[\x04Rewards\x01]");
        }
        if (later) {
          PrintToChat(client, " \x01These are saved for you and will be in your inventory soon:");
        }
      }
    } else if (strncmp(line, "D\t", 2) == 0 && auth[0] != '\0') {
      if (ExplodeString(line, "\t", parts, sizeof(parts), sizeof(parts[])) >= 6) {
        ShowDrop(client, persona, parts[1], StringToInt(parts[2]), StringToInt(parts[3]), StringToFloat(parts[4]),
                 StringToInt(parts[5]));
      }
    }
  }
  LogMessage("[CS:GO Project] Rewards: the host has the drops of %d player(s)%s.", players,
             waiting > 0 ? ", some are given a little later" : "");
  int staff = StaffOfReport(report);
  if (staff != -1) {
    PrintToChat(staff, " \x01[\x04Rewards\x01] Drops for %d player(s) %s (not counted against the daily limit).", players,
                waiting > 0 ? "are saved and arrive soon" : "were given");
  }
}
