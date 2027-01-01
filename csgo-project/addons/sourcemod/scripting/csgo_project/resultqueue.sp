/**
 * =============================================================================
 * CS:GO Project — resultqueue.sp
 *
 * The list of match results, item drops and reports that keep trying until the
 * host has them, and the file they are saved in. Nothing in it may ever be sent
 * in a changed form, or a result could be counted twice. Read the notes below
 * before changing anything here.
 * =============================================================================
 */

// ---------------------------------------------------------------------------
// Results that keep trying (7 Oct 2026), saved on the server (26 Oct 2026)
//
// A map's rating result, the series result and the report of who earned drops
// are kept here until the host says it has them, and sent again until it does.
// A few other reports are kept the same way (see ResultQueue_KindForEvent):
// the AFK removal, the trolling report, the abandon ban, and the "match
// failed to start" and "match cancelled" messages.
//
// THE LIST IS SAVED TO A FILE (26 Oct 2026). Every waiting entry is written
// to addons/sourcemod/data/csgo_project/results_waiting.txt the moment
// it is made, and taken out of the file only once the host answers that it
// has it. When the plugin starts (and at every map start) whatever is in the
// file is loaded and sent again. So a crash, a restart or a plugin reload no
// longer loses a result. The file is always written to a new name first and
// then renamed over the old one, so a half written file can never replace a
// good one. A line that is cut short is skipped when it is read.
//
// HOW LONG IT KEEPS TRYING: 15 seconds after the first try, then 30 seconds,
// 1 minute, 2 minutes, and then every 5 minutes, for 7 days. Only after 7
// days does it stop, and even then nothing is thrown away: the entry is
// written to results_not_sent.txt in the same folder so it can be put in by
// hand. A result the host refuses outright (a 4xx answer) goes there too.
//
// NEVER COUNTED TWICE. An entry is sent exactly as it was first made, byte
// for byte, however many times and after however many restarts: the text is
// built once and saved. The host spots a repeat by what is inside it: the
// match id and map number for a rating result, the "claim" line for a drops
// report, the player and match for an automatic report. Nothing in an entry
// changes on a resend (its time stamp included).
//
// pending_count.txt in the same folder always holds how many entries are
// still waiting (0 when everything has arrived). The restart scripts on the
// server box read it and never restart a server while it is above 0. They go
// by the number only. Its age is used for one thing: a note in their log when
// it has not been written for 30 minutes while results are waiting.
//
// It is written when the number changes, when the plugin starts and at every
// map start, and every 10 minutes while something is waiting (19 Dec 2026).
// It used to be written again every minute whatever it said, and putting the
// new copy in place made the whole server wait for the disk, 12 to 16 ms at a
// time, with nothing waiting at all.
//
// Only a failure to get through is tried again: no connection, a timeout, or
// the host answering with a 5xx error. A drops report is also tried again on a
// 404 (an older host that does not give drops yet) and a 403 (the host does not
// know this server's address yet), so neither can lose anybody's drops.
//
// LIGHT ENTRIES (23 Dec 2026): a player's !report and "recording finished"
// (demo_finished) are kept and sent again the same way, for the same 7 days,
// then written to results_not_sent.txt. They differ in three ways, so they
// never cost a match anything:
//   * they do not count in pending_count.txt, so they never hold a server
//     restart back (they are in the file, so a restart does not lose them).
//     The one exception: with all 128 places in memory full, entries that are
//     only in the file are counted whatever they are;
//   * the file is only written, and they are only sent, at a quiet moment:
//     outside a live match, in freeze time, or after a round has ended. One
//     made in the middle of a round waits in memory until the round ends;
//   * no "result_retry" line goes to the event log for them.
// The host counts each once: a recording by its file name (match_demos has
// the file name as its key and the host uses INSERT IGNORE); a report by its
// "ref" once the host stores it (see playerreports.sp), and until then by
// "one open report per reporter per player".
// ---------------------------------------------------------------------------
#define RESULT_QUEUE_SLOTS 128
#define RESULT_QUEUE_BODY 8192
#define RESULT_QUEUE_GIVE_UP_SECONDS 604800  // 7 days
#define RESULT_QUEUE_DROPS_ANSWER 98304      // 64 players with 15 items each
#define RESULT_QUEUE_LINE 17408              // one saved line: a whole entry with its special characters marked
#define RESULT_QUEUE_FOLDER "data/csgo_project"
#define RESULT_QUEUE_FILE "data/csgo_project/results_waiting.txt"
#define RESULT_QUEUE_COUNT_FILE "data/csgo_project/pending_count.txt"
#define RESULT_QUEUE_COUNT_REFRESH 600       // seconds; must stay well under the 30 minutes in the notes above
#define RESULT_QUEUE_UNSENT_FILE "data/csgo_project/results_not_sent.txt"

#define RESULT_KIND_ELO 0
#define RESULT_KIND_SERIES 1
#define RESULT_KIND_SPAWN 2  // before 23 Dec 2026: one player's items, sent with an account of ours. Only read from an old file
#define RESULT_KIND_EVENT 3  // another match event worth keeping (ResultQueue_KindForEvent)
#define RESULT_KIND_ABORT 4  // "the match failed to start" call to the matchmaking host (a GET to abort_url)
#define RESULT_KIND_DROPS 5  // who earned drops (rewards_send.sp); the address part of the entry is "match" or "staff"
#define RESULT_KIND_COUNT 6

static bool s_RqUsed[RESULT_QUEUE_SLOTS];
static int s_RqKind[RESULT_QUEUE_SLOTS];
static int s_RqTries[RESULT_QUEUE_SLOTS];     // sends made so far (since this server last started)
static int s_RqNextAt[RESULT_QUEUE_SLOTS];    // 0 = on its way right now; else the time to send again
static int s_RqGen[RESULT_QUEUE_SLOTS];       // so an answer for an old use of a slot is not mistaken for the new one
static int s_RqCreated[RESULT_QUEUE_SLOTS];   // when the entry was first made (kept in the file)
static char s_RqId[RESULT_QUEUE_SLOTS][32];   // the entry's own name in the file
static char s_RqLabel[RESULT_QUEUE_SLOTS][64];
static char s_RqUrl[RESULT_QUEUE_SLOTS][256]; // RESULT_KIND_ABORT: where to; RESULT_KIND_DROPS: match or staff; the others use the cvar
static char s_RqBody[RESULT_QUEUE_SLOTS][RESULT_QUEUE_BODY];
static bool s_RqUnsaved[RESULT_QUEUE_SLOTS];  // a light entry made mid-round: written to the file at the next quiet moment
#define RQ_ARRIVED_WAITING QUEUERULE_ARRIVED_WAITING  // s_RqNextAt: a light entry that arrived mid-round
static bool s_RqRoundRunning = false;          // between round_freeze_end and round_end
static bool s_RqRoundsHooked = false;
// Work space for reading and writing the file. Kept here rather than on the
// stack because one line can be 17 KB.
static char s_RqLine[RESULT_QUEUE_LINE];
static char s_RqEsc[RESULT_QUEUE_LINE];
static int s_RqIdCounter = -1;
// Entries that are in the file but not in memory (memory was full when they
// were made, or when they were loaded). Loaded as soon as there is room.
static int s_RqFileOnly = 0;
// Entries kept in results_not_sent.txt, for the launcher's Live servers page.
static int s_RqNotSent = 0;
// The number pending_count.txt is known to hold, and when it was written. -1
// when it is not known: not written yet, or the last try failed.
static int s_RqCountSaved = -1;
static int s_RqCountSavedAt = 0;

// --- saving -----------------------------------------------------------------

static void RQ_Path(char[] buffer, int maxlen, const char[] file) {
  BuildPath(Path_SM, buffer, maxlen, "%s", file);
}

static void RQ_EnsureFolder() {
  char dir[PLATFORM_MAX_PATH];
  RQ_Path(dir, sizeof(dir), RESULT_QUEUE_FOLDER);
  if (!DirExists(dir)) {
    CreateDirectory(dir, FPERM_U_READ | FPERM_U_WRITE | FPERM_U_EXEC | FPERM_G_READ | FPERM_G_EXEC |
                         FPERM_O_READ | FPERM_O_EXEC);
  }
}

/** Puts `temp` in place of `path`. On Linux a rename replaces the old file in one step. */
static bool RQ_Replace(const char[] path, const char[] temp) {
  if (RenameFile(path, temp)) {
    return true;
  }
  // Some systems will not rename over a file that is there already.
  DeleteFile(path);
  return RenameFile(path, temp);
}

/**
 * Marks the characters that would break a one-line-per-entry file: a
 * backslash, a new line, a carriage return and a tab. False when it does not
 * fit (never cut short).
 */
static bool RQ_Escape(const char[] input, char[] output, int maxlen) {
  int o = 0;
  for (int i = 0; input[i] != '\0'; i++) {
    char c = input[i];
    char mark = '\0';
    if (c == '\\') {
      mark = '\\';
    } else if (c == '\n') {
      mark = 'n';
    } else if (c == '\r') {
      mark = 'r';
    } else if (c == '\t') {
      mark = 't';
    }
    if (mark != '\0') {
      if (o + 2 >= maxlen) {
        return false;
      }
      output[o++] = '\\';
      output[o++] = mark;
    } else {
      if (o + 1 >= maxlen) {
        return false;
      }
      output[o++] = c;
    }
  }
  output[o] = '\0';
  return true;
}

// Turns a stored text back into what it was.
static void RQ_Unescape(const char[] input, char[] output, int maxlen) {
  int o = 0;
  for (int i = 0; input[i] != '\0' && o < maxlen - 1; i++) {
    char c = input[i];
    if (c == '\\' && input[i + 1] != '\0') {
      i++;
      char next = input[i];
      if (next == 'n') {
        c = '\n';
      } else if (next == 'r') {
        c = '\r';
      } else if (next == 't') {
        c = '\t';
      } else {
        c = next;
      }
    }
    output[o++] = c;
  }
  output[o] = '\0';
}

/**
 * One saved line: id, kind, time made, label, address, text, then "#end".
 * Separated by tabs. The "#end" shows the line was written in full.
 */
static bool RQ_WriteEntry(File out, const char[] id, int kind, int created, const char[] label,
                          const char[] url, const char[] body) {
  char head[96];
  Format(head, sizeof(head), "%s\t%d\t%d\t", id, kind, created);
  bool ok = out.WriteString(head, false);
  if (!RQ_Escape(label, s_RqEsc, sizeof(s_RqEsc))) {
    return false;
  }
  ok = out.WriteString(s_RqEsc, false) && ok;
  ok = out.WriteString("\t", false) && ok;
  if (!RQ_Escape(url, s_RqEsc, sizeof(s_RqEsc))) {
    return false;
  }
  ok = out.WriteString(s_RqEsc, false) && ok;
  ok = out.WriteString("\t", false) && ok;
  if (!RQ_Escape(body, s_RqEsc, sizeof(s_RqEsc))) {
    return false;
  }
  ok = out.WriteString(s_RqEsc, false) && ok;
  ok = out.WriteString("\t#end\n", false) && ok;
  return ok;
}

/**
 * True when a line read from the file was written in full and starts the
 * way an entry does (its id begins with a digit). Takes the line ending off.
 */
static bool RQ_LineComplete(char[] line) {
  int len = strlen(line);
  while (len > 0 && (line[len - 1] == '\n' || line[len - 1] == '\r')) {
    line[--len] = '\0';
  }
  return len > 5 && line[0] >= '0' && line[0] <= '9' && StrEqual(line[len - 5], "\t#end");
}

/** The entry's id: the line up to its first tab. */
static void RQ_LineId(const char[] line, char[] id, int maxlen) {
  int i = 0;
  while (line[i] != '\0' && line[i] != '\t' && i < maxlen - 1) {
    id[i] = line[i];
    i++;
  }
  id[i] = '\0';
}

static int RQ_FindById(const char[] id) {
  if (id[0] == '\0') {
    return -1;
  }
  for (int i = 0; i < RESULT_QUEUE_SLOTS; i++) {
    if (s_RqUsed[i] && StrEqual(s_RqId[i], id)) {
      return i;
    }
  }
  return -1;
}

static int RQ_FreeSlot() {
  for (int i = 0; i < RESULT_QUEUE_SLOTS; i++) {
    if (!s_RqUsed[i]) {
      return i;
    }
  }
  return -1;
}

/** A light entry (see the notes at the top): a !report or a "recording finished". */
static bool RQ_IsLight(int slot) {
  return s_RqKind[slot] == RESULT_KIND_EVENT &&
         (StrEqual(s_RqLabel[slot], "player_report") || StrEqual(s_RqLabel[slot], "demo_finished"));
}

/** Entries in memory that hold a server restart back (everything but light ones). */
static int RQ_HoldingCount() {
  int used = 0;
  for (int i = 0; i < RESULT_QUEUE_SLOTS; i++) {
    if (s_RqUsed[i] && !RQ_IsLight(i)) {
      used++;
    }
  }
  return used;
}

public void RQ_Event_FreezeEnd(Event event, const char[] name, bool dontBroadcast) {
  s_RqRoundRunning = true;
}

public void RQ_Event_RoundOver(Event event, const char[] name, bool dontBroadcast) {
  s_RqRoundRunning = false;
}

/** A new map starts outside a round. */
void ResultQueue_OnMapStart() {
  s_RqRoundRunning = false;
}

/** True when writing a file or sending cannot be felt in a match: no live match, freeze time, or the round is over. */
bool ResultQueue_Quiet() {
  if (!s_RqRoundsHooked) {
    s_RqRoundsHooked = true;
    HookEvent("round_freeze_end", RQ_Event_FreezeEnd, EventHookMode_PostNoCopy);
    HookEvent("round_end", RQ_Event_RoundOver, EventHookMode_PostNoCopy);
    HookEvent("round_prestart", RQ_Event_RoundOver, EventHookMode_PostNoCopy);
  }
  return !IsMatchLive() || !s_RqRoundRunning;
}

static void RQ_NewId(char[] id, int maxlen) {
  if (s_RqIdCounter < 0) {
    s_RqIdCounter = GetURandomInt() % 1000000;
  }
  s_RqIdCounter = (s_RqIdCounter + 1) % 100000000;
  Format(id, maxlen, "%d-%d", GetTime(), s_RqIdCounter);
}

/** Writes how many entries are still waiting, for the restart scripts on the server box. */
static void RQ_WriteCount(int count) {
  s_RqCountSaved = -1;  // until it is in place, so a failed write is tried again
  RQ_EnsureFolder();
  char path[PLATFORM_MAX_PATH], temp[PLATFORM_MAX_PATH];
  RQ_Path(path, sizeof(path), RESULT_QUEUE_COUNT_FILE);
  Format(temp, sizeof(temp), "%s.new", path);
  File out = OpenFile(temp, "w");
  if (out == null) {
    LogError("[CS:GO Project] Could not write %s.", temp);
    return;
  }
  out.WriteLine("%d", count);
  delete out;
  if (!RQ_Replace(path, temp)) {
    LogError("[CS:GO Project] Could not put %s in place.", path);
    return;
  }
  s_RqCountSaved = count;
  s_RqCountSavedAt = GetTime();
}

/**
 * Looked at once a minute: writes the count again only if the file needs it.
 * That is when the number in it is wrong or not known, when the file has gone
 * (the restart scripts take no file to mean nothing is waiting), or when
 * results are waiting and it is getting old.
 */
static void RQ_KeepCountRight() {
  int count = RQ_HoldingCount() + s_RqFileOnly;
  char path[PLATFORM_MAX_PATH];
  RQ_Path(path, sizeof(path), RESULT_QUEUE_COUNT_FILE);
  if (count != s_RqCountSaved || !FileExists(path) ||
      (count > 0 && GetTime() - s_RqCountSavedAt >= RESULT_QUEUE_COUNT_REFRESH)) {
    RQ_WriteCount(count);
  }
}

/**
 * Writes the whole waiting list to the file again: the entries in memory,
 * plus any that are only in the file. `removeId` is an entry that has just
 * arrived (or been given up) and is left out.
 */
static void RQ_Save(const char[] removeId) {
  RQ_EnsureFolder();
  char path[PLATFORM_MAX_PATH], temp[PLATFORM_MAX_PATH];
  RQ_Path(path, sizeof(path), RESULT_QUEUE_FILE);
  Format(temp, sizeof(temp), "%s.new", path);
  File out = OpenFile(temp, "w");
  if (out == null) {
    LogError("[CS:GO Project] Could not write %s, so the waiting results were not saved this time.", temp);
    return;
  }
  bool ok = true;
  int count = 0;
  int fileOnly = 0;
  char id[32];
  File saved = OpenFile(path, "r");
  if (saved != null) {
    while (saved.ReadLine(s_RqLine, sizeof(s_RqLine))) {
      if (!RQ_LineComplete(s_RqLine)) {
        continue;
      }
      RQ_LineId(s_RqLine, id, sizeof(id));
      if (id[0] == '\0' || StrEqual(id, removeId) || RQ_FindById(id) != -1) {
        continue;  // gone, or written below from memory
      }
      ok = out.WriteString(s_RqLine, false) && ok;
      ok = out.WriteString("\n", false) && ok;
      count++;
      fileOnly++;
    }
    delete saved;
  }
  for (int i = 0; i < RESULT_QUEUE_SLOTS; i++) {
    if (!s_RqUsed[i]) {
      continue;
    }
    if (!RQ_WriteEntry(out, s_RqId[i], s_RqKind[i], s_RqCreated[i], s_RqLabel[i], s_RqUrl[i], s_RqBody[i])) {
      ok = false;
    }
    if (!RQ_IsLight(i)) {
      count++;  // light entries never hold a restart back
    }
  }
  delete out;
  if (!ok) {
    LogError("[CS:GO Project] Writing %s failed (is the disk full?). The last good copy was kept.", temp);
    DeleteFile(temp);
    return;
  }
  if (!RQ_Replace(path, temp)) {
    LogError("[CS:GO Project] Could not put %s in place. The last good copy was kept.", path);
    return;
  }
  s_RqFileOnly = fileOnly;
  for (int i = 0; i < RESULT_QUEUE_SLOTS; i++) {
    s_RqUnsaved[i] = false;  // all of them are in the file now
  }
  RQ_WriteCount(count);
}

/** Adds one line to the end of a file (results_not_sent.txt, or the waiting file when memory is full). */
static bool RQ_AppendEntry(const char[] file, const char[] id, int kind, int created, const char[] label,
                           const char[] url, const char[] body) {
  RQ_EnsureFolder();
  char path[PLATFORM_MAX_PATH];
  RQ_Path(path, sizeof(path), file);
  File out = OpenFile(path, "a");
  if (out == null) {
    return false;
  }
  bool ok = RQ_WriteEntry(out, id, kind, created, label, url, body);
  delete out;
  return ok;
}

/** How many entries results_not_sent.txt holds. Read once a map: staff may have tidied it. */
static void RQ_CountNotSent() {
  s_RqNotSent = 0;
  char path[PLATFORM_MAX_PATH];
  RQ_Path(path, sizeof(path), RESULT_QUEUE_UNSENT_FILE);
  File kept = OpenFile(path, "r");
  if (kept == null) {
    return;
  }
  while (kept.ReadLine(s_RqLine, sizeof(s_RqLine))) {
    if (RQ_LineComplete(s_RqLine)) {
      s_RqNotSent++;
    }
  }
  delete kept;
}

/**
 * Entries that still have to reach the host, and entries kept to be put in by
 * hand. The Ghost Hunt plugin's drop reports count too (its drops_send.sp, one
 * file each): on a normal map it leaves this answer to the main plugin.
 */
void ResultQueue_Counts(int& waiting, int& notSent) {
  waiting = RQ_HoldingCount() + s_RqFileOnly;
  notSent = s_RqNotSent;
  char path[PLATFORM_MAX_PATH], name[96];
  BuildPath(Path_SM, path, sizeof(path), "data/csgo_project/ghosthunt_drops");
  DirectoryListing files = OpenDirectory(path);
  if (files == null) {
    return;
  }
  FileType type;
  while (files.GetNext(name, sizeof(name), type)) {
    int len = strlen(name);
    if (type != FileType_File || len < 9) {
      continue;
    }
    if (StrEqual(name[len - 4], ".txt")) {
      waiting++;
    } else if (StrEqual(name[len - 9], ".not_sent")) {
      notSent++;
    }
  }
  delete files;
}

/** Keeps a copy of an entry that will not be sent again, so it is never lost. */
static bool RQ_KeepUnsent(int slot, const char[] why) {
  if (StrEqual(s_RqLabel[slot], "player_report")) {
    Reports_OnReportGivenUp(s_RqBody[slot]);  // refused, or 7 days: the reporter is not told it arrived
  }
  char label[192];
  Format(label, sizeof(label), "%s (%s)", s_RqLabel[slot], why);
  if (RQ_AppendEntry(RESULT_QUEUE_UNSENT_FILE, s_RqId[slot], s_RqKind[slot], s_RqCreated[slot], label,
                     s_RqUrl[slot], s_RqBody[slot])) {
    s_RqNotSent++;
    LogError("[CS:GO Project] %s is saved in addons/sourcemod/%s so it can be put in by hand.",
             s_RqLabel[slot], RESULT_QUEUE_UNSENT_FILE);
    return true;
  }
  LogError("[CS:GO Project] %s could not even be saved to %s. It is still in logs/csgo_project_events.log.",
           s_RqLabel[slot], RESULT_QUEUE_UNSENT_FILE);
  return false;
}

/**
 * Loads saved entries that are not in memory yet into any free slots. Called
 * when the plugin starts, at every map start, and when a slot comes free.
 * Each one loaded is sent again a few seconds later.
 */
void ResultQueue_LoadSaved() {
  RQ_CountNotSent();
  char path[PLATFORM_MAX_PATH];
  RQ_Path(path, sizeof(path), RESULT_QUEUE_FILE);
  File saved = OpenFile(path, "r");
  if (saved == null) {
    s_RqFileOnly = 0;
    RQ_WriteCount(RQ_HoldingCount());
    return;
  }
  int now = GetTime();
  int loaded = 0;
  int left = 0;
  int broken = 0;
  char id[32];
  while (saved.ReadLine(s_RqLine, sizeof(s_RqLine))) {
    if (!RQ_LineComplete(s_RqLine)) {
      if (s_RqLine[0] != '\0') {
        broken++;
      }
      continue;
    }
    RQ_LineId(s_RqLine, id, sizeof(id));
    if (id[0] == '\0' || RQ_FindById(id) != -1) {
      continue;
    }
    // Split into its seven parts.
    int starts[7];
    int parts = 1;
    starts[0] = 0;
    for (int i = 0; s_RqLine[i] != '\0' && parts < 7; i++) {
      if (s_RqLine[i] == '\t') {
        s_RqLine[i] = '\0';
        starts[parts++] = i + 1;
      }
    }
    int kind = (parts == 7) ? StringToInt(s_RqLine[starts[1]]) : -1;
    int created = (parts == 7) ? StringToInt(s_RqLine[starts[2]]) : 0;
    if (kind < 0 || kind >= RESULT_KIND_COUNT || created <= 0) {
      broken++;
      continue;
    }
    int slot = RQ_FreeSlot();
    if (slot == -1) {
      left++;
      continue;
    }
    s_RqUsed[slot] = true;
    s_RqKind[slot] = kind;
    s_RqTries[slot] = 1;
    s_RqUnsaved[slot] = false;
    // A few seconds apart, and not before the server has had time to start.
    s_RqNextAt[slot] = now + 10 + loaded * 2;
    s_RqGen[slot]++;
    s_RqCreated[slot] = created;
    strcopy(s_RqId[slot], sizeof(s_RqId[]), id);
    RQ_Unescape(s_RqLine[starts[3]], s_RqLabel[slot], sizeof(s_RqLabel[]));
    RQ_Unescape(s_RqLine[starts[4]], s_RqUrl[slot], sizeof(s_RqUrl[]));
    RQ_Unescape(s_RqLine[starts[5]], s_RqBody[slot], RESULT_QUEUE_BODY);
    loaded++;
  }
  delete saved;
  s_RqFileOnly = left;
  if (loaded > 0) {
    LogMessage("[CS:GO Project] %d saved result(s) that had not reached the host yet are being sent again.", loaded);
  }
  if (broken > 0) {
    LogError("[CS:GO Project] %d line(s) in addons/sourcemod/%s were not complete and were skipped.",
             broken, RESULT_QUEUE_FILE);
  }
  RQ_WriteCount(RQ_HoldingCount() + left);
}

// --- the list ---------------------------------------------------------------

/**
 * Keeps one thing to be sent, and saves it to the file straight away.
 * Returns its slot; -2 when memory is full (it is then saved in the file
 * only, and sent from there once there is room); -1 when it is too big to
 * keep whole (it is then sent once, as before).
 */
int ResultQueue_Add(int kind, const char[] body, const char[] label, const char[] url = "") {
  if (strlen(body) >= RESULT_QUEUE_BODY - 1) {
    return -1;  // would not fit whole; never send a cut-off copy
  }
  char id[32];
  RQ_NewId(id, sizeof(id));
  int slot = RQ_FreeSlot();
  if (slot == -1) {
    if (RQ_AppendEntry(RESULT_QUEUE_FILE, id, kind, GetTime(), label, url, body)) {
      s_RqFileOnly++;
      RQ_WriteCount(RQ_HoldingCount() + s_RqFileOnly);
      LogMessage("[CS:GO Project] %d results are already waiting to be sent; %s is saved and goes once there is room.",
                 RESULT_QUEUE_SLOTS, label);
      return -2;
    }
    LogError("[CS:GO Project] The list of results waiting to be sent is full (%d) and the file could not be written; %s is sent once only.",
             RESULT_QUEUE_SLOTS, label);
    return -1;
  }
  s_RqUsed[slot] = true;
  s_RqKind[slot] = kind;
  s_RqTries[slot] = 1;
  s_RqNextAt[slot] = 0;
  s_RqGen[slot]++;
  s_RqCreated[slot] = GetTime();
  strcopy(s_RqId[slot], sizeof(s_RqId[]), id);
  strcopy(s_RqLabel[slot], sizeof(s_RqLabel[]), label);
  strcopy(s_RqUrl[slot], sizeof(s_RqUrl[]), url);
  strcopy(s_RqBody[slot], RESULT_QUEUE_BODY, body);
  s_RqUnsaved[slot] = false;
  if (RQ_IsLight(slot) && !ResultQueue_Quiet()) {
    // Mid-round: no file written and nothing sent until the round is over
    // (Timer_ResultQueue). Until then it is in memory and in the event log.
    s_RqUnsaved[slot] = true;
    s_RqNextAt[slot] = 1;
    return slot;
  }
  RQ_Save("");
  return slot;
}

/** False for a light entry held back until the round is over (Timer_ResultQueue sends it). */
bool ResultQueue_SendNow(int slot) {
  return slot >= 0 && slot < RESULT_QUEUE_SLOTS && s_RqUsed[slot] && s_RqNextAt[slot] == 0;
}

/**
 * Will an event of this name be kept and sent again (true), or sent once
 * (false)? Used for what the player is told after !report.
 */
bool ResultQueue_WillKeep(const char[] eventName) {
#if defined _SteamWorks_Included
  char url[512];
  g_RemoteLogURLCvar.GetString(url, sizeof(url));
  return url[0] != '\0' && Http_Available() && ResultQueue_KindForEvent(eventName) != -1;
#else
  return false;
#endif
}

/**
 * The "match failed to start" call to the matchmaking host, kept and tried
 * again like a result (coordinator.sp). Safe to repeat: the host cancels the
 * lobby once, and answers a repeat with "unknown lobby" (409), which is then
 * dropped. True when it was taken (sent now, or saved to be sent later).
 */
bool ResultQueue_AddAbortCall(const char[] url) {
#if defined _SteamWorks_Included
  if (!Http_Available()) {
    return false;
  }
  int slot = ResultQueue_Add(RESULT_KIND_ABORT, "", "match_start_failed call", url);
  if (slot >= 0) {
    ResultQueue_SendEvent(slot);
    return true;
  }
  return slot == -2;
#else
  return false;
#endif
}

/**
 * Which events are kept and tried again, and as what (-1 = sent once, as
 * before). Each of these is safe to send twice: the host spots the repeat
 * and does not count it again (map_elo_result by match id and map number;
 * series_result is only read for Weekly Cup matches, whose bracket moves
 * once; the AFK and trolling reports are filed once per player per map;
 * series_cancelled and match_abandoned only release a lobby that is then
 * gone; 16 Dec 2026: player_abandoned gives the matchmaking ban for leaving
 * and player_unabandoned takes it back, and the host gives or takes it back
 * once per player per match whatever the repeats; match_start_failed is not
 * read by this host at all and is only kept in case a later host does).
 *
 * 23 Dec 2026: the in-game !report (player_report) and "recording finished"
 * (demo_finished) are kept now, as light entries (see the notes at the top).
 * A recording is counted once by its file name. A report carries a "ref" of
 * its own; until the host stores and checks that, the host's "one open
 * report per reporter per player" stops a repeat while the first is open.
 */
int ResultQueue_KindForEvent(const char[] eventName) {
  if (StrEqual(eventName, "map_elo_result")) {
    return RESULT_KIND_ELO;
  }
  if (StrEqual(eventName, "series_result")) {
    return RESULT_KIND_SERIES;
  }
  if (StrEqual(eventName, "player_afk_removed") || StrEqual(eventName, "player_auto_report") ||
      StrEqual(eventName, "player_abandoned") || StrEqual(eventName, "player_unabandoned") ||
      StrEqual(eventName, "match_start_failed") ||
      // 23 Dec 2026: the host now answers "not saved" for these, so they are
      // kept too, as light entries (see the notes at the top).
      StrEqual(eventName, "player_report") || StrEqual(eventName, "demo_finished") ||
      StrEqual(eventName, "series_cancelled") || StrEqual(eventName, "match_abandoned")) {
    return RESULT_KIND_EVENT;
  }
  return -1;
}

/** The number handed to the HTTP request, and back to a slot (-1 if that use of the slot is over). */
int ResultQueue_Ticket(int slot) {
  return s_RqGen[slot] * RESULT_QUEUE_SLOTS + slot;
}

int ResultQueue_SlotOfTicket(int ticket) {
  if (ticket < 0) {
    return -1;
  }
  int slot = ticket % RESULT_QUEUE_SLOTS;
  if (!s_RqUsed[slot] || s_RqGen[slot] != ticket / RESULT_QUEUE_SLOTS) {
    return -1;
  }
  return slot;
}

/** Frees a slot, takes the entry out of the file, and loads a saved one if any were waiting for room. */
static void RQ_Free(int slot) {
  char id[32];
  strcopy(id, sizeof(id), s_RqId[slot]);
  s_RqUsed[slot] = false;
  s_RqId[slot][0] = '\0';
  RQ_Save(id);
  if (s_RqFileOnly > 0) {
    ResultQueue_LoadSaved();
  }
}

/** It arrived. */
void ResultQueue_Done(int slot) {
  if (slot < 0 || slot >= RESULT_QUEUE_SLOTS || !s_RqUsed[slot]) {
    return;
  }
  if (s_RqTries[slot] > 1) {
    LogMessage("[CS:GO Project] %s reached the host on try %d.", s_RqLabel[slot], s_RqTries[slot]);
  }
  if (StrEqual(s_RqLabel[slot], "player_report")) {
    Reports_OnReportArrived(s_RqBody[slot]);
  }
  if (RQ_IsLight(slot) && !ResultQueue_Quiet()) {
    // Taken out of the file at the next quiet moment, not mid-round.
    s_RqNextAt[slot] = RQ_ARRIVED_WAITING;
    return;
  }
  RQ_Free(slot);
}

/** Stops trying without another word (the caller has logged why). */
void ResultQueue_Drop(int slot) {
  if (slot >= 0 && slot < RESULT_QUEUE_SLOTS && s_RqUsed[slot]) {
    RQ_Free(slot);
  }
}

/** The host refused it outright: a copy is kept in results_not_sent.txt, then it is dropped. */
void ResultQueue_Refused(int slot, int statusCode) {
  if (slot < 0 || slot >= RESULT_QUEUE_SLOTS || !s_RqUsed[slot]) {
    return;
  }
  if (s_RqKind[slot] == RESULT_KIND_ABORT) {
    // The lobby is already gone (cancelled by an earlier try, or cleared by
    // the host's own timeout). Nothing is lost.
    LogMessage("[CS:GO Project] The matchmaking host no longer had that lobby (HTTP status %d); nothing more to tell it.",
               statusCode);
  } else {
    char why[48];
    Format(why, sizeof(why), "refused by the host, HTTP status %d", statusCode);
    RQ_KeepUnsent(slot, why);
  }
  ResultQueue_Drop(slot);
}

/** How long to wait after a try before the next one. */
static int RQ_WaitAfterTry(int tries) {
  switch (tries) {
    case 1: {
      return 15;
    }
    case 2: {
      return 30;
    }
    case 3: {
      return 60;
    }
    case 4: {
      return 120;
    }
  }
  return 300;
}

/**
 * It did not get through. Returns true when it will be sent again, false
 * when it has been trying for 7 days (it is then saved in
 * results_not_sent.txt, the slot is free and the caller says so in the log
 * in its own words).
 */
bool ResultQueue_Failed(int slot, int statusCode) {
  if (slot < 0 || slot >= RESULT_QUEUE_SLOTS || !s_RqUsed[slot]) {
    return false;
  }
  int now = GetTime();
  if (now - s_RqCreated[slot] >= RESULT_QUEUE_GIVE_UP_SECONDS) {
    LogError("[CS:GO Project] %s did NOT reach the host in 7 days of trying (last HTTP status %d).",
             s_RqLabel[slot], statusCode);
    RQ_KeepUnsent(slot, "not sent in 7 days");
    ResultQueue_Drop(slot);
    return false;
  }
  if (s_RqKind[slot] == RESULT_KIND_DROPS && s_RqTries[slot] == 1) {
    Rewards_SayLater(s_RqBody[slot]);
  }
  int wait = RQ_WaitAfterTry(s_RqTries[slot]);
  s_RqNextAt[slot] = now + wait;
  // Every try is logged at first, then about once an hour, so a long host
  // outage does not fill the log.
  if (s_RqTries[slot] <= 5 || s_RqTries[slot] % 12 == 0) {
    LogMessage("[CS:GO Project] %s did not reach the host (HTTP status %d). Try %d; trying again in %d seconds. It is saved on this server, so a restart does not lose it.",
               s_RqLabel[slot], statusCode, s_RqTries[slot], wait);
  }
  return true;
}

/**
 * A player's items that an older plugin (before 23 Dec 2026) had not sent yet.
 * It used an account the host no longer takes them from, so they are kept to be
 * given by hand: who, and the ITEM lines, without the account's sign-in lines.
 */
static void RQ_KeepOldDrop(int slot) {
  int from = StrContains(s_RqBody[slot], "target=");
  if (from > 0) {
    int o = 0;
    while (s_RqBody[slot][from] != '\0') {
      s_RqBody[slot][o++] = s_RqBody[slot][from++];
    }
    s_RqBody[slot][o] = '\0';
  }
  if (RQ_KeepUnsent(slot, "from the older plugin, give by hand")) {
    RQ_Free(slot);
  } else {
    s_RqNextAt[slot] = GetTime() + 300;  // a full disk, say: kept here until it can be written
  }
}

/** Started once in OnPluginStart; carries on across map changes. */
public Action Timer_ResultQueue(Handle timer) {
  int now = GetTime();
  static int s_CountCheckedAt = 0;
  if (now - s_CountCheckedAt >= 60) {
    s_CountCheckedAt = now;
    RQ_KeepCountRight();
  }
  bool quiet = ResultQueue_Quiet();
  // Light entries made mid-round are written to the file once the round is
  // over. If that fails (a full disk), they are sent anyway, and the save is
  // tried again once a minute, not every 5 seconds (review 23 Dec 2026).
  static int s_SaveFailedAt = 0;
  bool saveNow = false;
  for (int i = 0; i < RESULT_QUEUE_SLOTS; i++) {
    if (s_RqUsed[i] && s_RqUnsaved[i] && quiet) {
      saveNow = true;
    }
  }
  if (saveNow && (s_SaveFailedAt == 0 || now - s_SaveFailedAt >= 60)) {
    RQ_Save("");
    s_SaveFailedAt = 0;
    for (int i = 0; i < RESULT_QUEUE_SLOTS; i++) {
      if (s_RqUsed[i] && s_RqUnsaved[i]) {
        s_SaveFailedAt = now;
      }
    }
  }
  for (int i = 0; i < RESULT_QUEUE_SLOTS; i++) {
    if (!s_RqUsed[i]) {
      continue;
    }
    if (s_RqKind[i] == RESULT_KIND_SPAWN) {
      if (now >= s_RqNextAt[i]) {
        RQ_KeepOldDrop(i);
      }
      continue;
    }
    bool light = RQ_IsLight(i);
    int step = QueueRule_Step(light, quiet, s_RqNextAt[i], s_RqTries[i], now);
    if (step == QSTEP_SKIP) {
      continue;
    }
    if (step == QSTEP_FREE) {
      RQ_Free(i);
      continue;
    }
    if (step == QSTEP_FIRST) {
      // Its first send, held back from mid-round: not a retry.
      s_RqNextAt[i] = 0;
      ResultQueue_SendEvent(i);
      continue;
    }
    s_RqNextAt[i] = 0;
    s_RqTries[i]++;
    // A line in the local event log for every retry. It is the record of the
    // retry, and it also keeps the restart watcher on the server box from
    // restarting this server while a result is still on its way (it waits for
    // this file to have been quiet for a minute, and for pending_count.txt
    // to say 0).
    if (s_EventLogFile != null && !light) {
      s_EventLogFile.WriteLine("{\"event\": \"result_retry\", \"what\": \"%s\", \"try\": %d, \"timestamp\": %d}",
                               s_RqLabel[i], s_RqTries[i], now);
      s_EventLogFile.Flush();
    }
    ResultQueue_SendEvent(i);
  }
  return Plugin_Continue;
}

/**
 * Sends (or sends again) a kept match event to csgop_remote_log_url, or the
 * kept "match failed to start" call to its own address.
 */
void ResultQueue_SendEvent(int slot) {
#if defined _SteamWorks_Included
  bool isElo = (s_RqKind[slot] == RESULT_KIND_ELO);
  bool isAbort = (s_RqKind[slot] == RESULT_KIND_ABORT);
  bool isDrops = (s_RqKind[slot] == RESULT_KIND_DROPS);
  char url[512];
  if (isAbort) {
    strcopy(url, sizeof(url), s_RqUrl[slot]);
  } else if (isDrops) {
    Rewards_ReportUrl(s_RqUrl[slot], url, sizeof(url));
  } else {
    g_RemoteLogURLCvar.GetString(url, sizeof(url));
  }
  // No address (yet) or no SteamWorks (yet): kept and tried again, never
  // dropped. Right after a restart the settings may not have been read yet.
  Handle request = (strlen(url) > 0) ? Csgop_NewHttpRequest(isAbort ? k_EHTTPMethodGET : k_EHTTPMethodPOST, url) : null;
  if (request == null) {
    if (!ResultQueue_Failed(slot, 0) && isElo) {
      LogError("[CS:GO Project] Elo result POST to %s failed (HTTP status 0); no [ELO] chat message.", url);
    }
    return;
  }
  if (isDrops) {
    SteamWorks_SetHTTPRequestRawPostBody(request, "text/plain", s_RqBody[slot], strlen(s_RqBody[slot]));
  } else if (!isAbort) {
    SteamWorks_SetHTTPRequestRawPostBody(request, "application/json", s_RqBody[slot], strlen(s_RqBody[slot]));
    char headerKey[128], headerValue[256];
    g_RemoteLogHeaderKeyCvar.GetString(headerKey, sizeof(headerKey));
    g_RemoteLogHeaderValueCvar.GetString(headerValue, sizeof(headerValue));
    if (strlen(headerKey) > 0 && strlen(headerValue) > 0) {
      SteamWorks_SetHTTPRequestHeaderValue(request, headerKey, headerValue);
    }
  }
  SteamWorks_SetHTTPRequestNetworkActivityTimeout(request, 10);
  SteamWorks_SetHTTPRequestContextValue(request, ResultQueue_Ticket(slot));
  SteamWorks_SetHTTPCallbacks(request, ResultEventCallback);
  if (!Http_Send(request, s_RqLabel[slot])) {
    if (!ResultQueue_Failed(slot, 0) && isElo) {
      LogError("[CS:GO Project] Elo result POST to %s failed (HTTP status 0); no [ELO] chat message.", url);
    }
  }
#else
  ResultQueue_Drop(slot);
#endif
}

#if defined _SteamWorks_Included
/** The host's answer to a drops report. It only has them when it says so. */
static void RQ_DropsAnswered(int slot, Handle request, bool through, int code) {
  static char answer[RESULT_QUEUE_DROPS_ANSWER];
  answer[0] = '\0';
  if (through) {
    ReadResponseBody(request, answer, sizeof(answer));
  }
  if (StrContains(answer, "ok=1") == 0) {
    static char report[RESULT_QUEUE_BODY];
    strcopy(report, sizeof(report), s_RqBody[slot]);
    ResultQueue_Done(slot);  // first: nothing below may ever stop it being noted
    Rewards_ShowAnswer(report, answer);
  } else if (StrContains(answer, "ok=0") == 0) {
    Rewards_ReportRefused(s_RqBody[slot], answer);
    if (StrEqual(s_RqUrl[slot], "staff")) {
      ResultQueue_Drop(slot);  // whoever asked has been told why
    } else {
      ResultQueue_Refused(slot, code);
    }
  } else {
    ResultQueue_Failed(slot, code);
  }
}

/**
 * The host's answer to a kept match event. A rating result that got through
 * is read for the [ELO] chat lines exactly as before.
 */
public void ResultEventCallback(Handle request, bool failure, bool requestSuccessful,
                                EHTTPStatusCode statusCode, any ticket) {
  int slot = ResultQueue_SlotOfTicket(ticket);
  bool isElo = (slot != -1 && s_RqKind[slot] == RESULT_KIND_ELO);
  int code = view_as<int>(statusCode);
  bool through = !failure && requestSuccessful && code >= 200 && code < 300;

  if (slot != -1 && s_RqKind[slot] == RESULT_KIND_DROPS) {
    RQ_DropsAnswered(slot, request, through, code);
    delete request;
    return;
  }

  if (through) {
    if (isElo && statusCode == k_EHTTPStatusCode200OK) {
      int size;
      if (SteamWorks_GetHTTPResponseBodySize(request, size) && size > 0 && size < 16384) {
        char[] body = new char[size + 1];
        if (SteamWorks_GetHTTPResponseBodyData(request, body, size)) {
          body[size] = '\0';
          AnnounceEloResults(body);
        }
      }
    }
    ResultQueue_Done(slot);
    delete request;
    return;
  }

  bool worthAnotherTry = failure || !requestSuccessful || code == 0 || code >= 500;
  bool tryingAgain = false;
  if (slot != -1) {
    if (worthAnotherTry) {
      tryingAgain = ResultQueue_Failed(slot, code);
    } else {
      LogError("[CS:GO Project] The host refused %s (HTTP status %d); not sent again.", s_RqLabel[slot], code);
      ResultQueue_Refused(slot, code);
    }
  }
  if (!tryingAgain && isElo) {
    // The wording the restart watcher on the server box looks for.
    char url[512];
    g_RemoteLogURLCvar.GetString(url, sizeof(url));
    LogError("[CS:GO Project] Elo result POST to %s failed (HTTP status %d%s); no [ELO] chat message.",
             url, code,
             (statusCode == k_EHTTPStatusCodeInvalid) ? " — host unreachable: check URL scheme/host/port and that the coordinator is running" : "");
  }
  delete request;
}
#endif
