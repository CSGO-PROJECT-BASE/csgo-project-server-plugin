/**
 * =============================================================================
 * CS:GO Project — chatsafe.sp (22 Dec 2026)
 *
 * Makes player text safe to put inside a chat line the plugin builds itself
 * (names_chat.sp puts a player's chat line into the part of the message that
 * each player's game reads as the pattern of the line).
 *
 * What it does to the text, byte by byte:
 *  - colour codes and every other control byte (0x01 to 0x1F and 0x7F) are
 *    taken out: no fake colours, no fake "Console:" second line;
 *  - a % followed by a letter becomes a full-width percent (looks the same),
 *    so "%s1" or "%n" can never be read as a slot by the player's game;
 *    "100%" and "50% off" are left as they are;
 *  - broken UTF-8 (a cut-off or made-up character) is taken out;
 *  - < and > become full-width ones (look nearly the same), and & before a
 *    letter or # becomes a full-width &, so the player's game can never read
 *    text as markup such as <b> or <font color> (review, 22 Dec 2026: the
 *    text sits where the game reads the line's pattern, so this could not be
 *    ruled out from the desk);
 *  - direction overrides, embeddings and isolates, and line and paragraph
 *    separators, are taken out (they reverse or split the line). The plain
 *    left-to-right and right-to-left marks (and the Arabic letter mark) are
 *    kept: they have no reach beyond the letters next to them, and they keep
 *    a full stop at the right end of an Arabic or Hebrew line;
 *  - piles of accent marks on one letter ("zalgo") are cut to 2 per letter;
 *  - the result always fits the buffer and never ends in half a character.
 *
 * Pure code, no SourceMod calls, so tools\chatsafe-test runs it outside the
 * game.
 * =============================================================================
 */

#define CHATSAFE_MAX_MARKS 2

/** Length in bytes of the UTF-8 character that starts with this byte, or 0 if it cannot start one. */
stock int ChatSafe_SeqLen(int lead) {
  if (lead < 0x80) {
    return 1;
  }
  if (lead >= 0xC2 && lead <= 0xDF) {
    return 2;
  }
  if (lead >= 0xE0 && lead <= 0xEF) {
    return 3;
  }
  if (lead >= 0xF0 && lead <= 0xF4) {
    return 4;
  }
  return 0;
}

/** True for accent marks that pile onto the letter before them. */
stock bool ChatSafe_IsMark(int cp) {
  return (cp >= 0x0300 && cp <= 0x036F) || (cp >= 0x1AB0 && cp <= 0x1AFF) ||
         (cp >= 0x1DC0 && cp <= 0x1DFF) || (cp >= 0x20D0 && cp <= 0x20FF) ||
         (cp >= 0xFE20 && cp <= 0xFE2F) || (cp >= 0x0483 && cp <= 0x0489);
}

/** True for invisible characters that change the direction or split the line. */
stock bool ChatSafe_IsBad(int cp) {
  return cp == 0x2028 || cp == 0x2029 ||
         (cp >= 0x202A && cp <= 0x202E) || (cp >= 0x2066 && cp <= 0x2069) ||
         cp == 0xFEFF || (cp >= 0xFFF9 && cp <= 0xFFFB) || (cp >= 0x80 && cp <= 0x9F);
}

stock bool ChatSafe_IsAsciiLetter(int c) {
  return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');
}

/**
 * The last byte of the full-width stand-in (EF BC xx) for a character that
 * must not reach the player's game as it is, or 0 to keep it. "next" is the
 * byte after it.
 */
stock int ChatSafe_WideFor(int c, int next) {
  if (c == '%' && ChatSafe_IsAsciiLetter(next)) {
    return 0x85;  // U+FF05
  }
  if (c == '<') {
    return 0x9C;  // U+FF1C
  }
  if (c == '>') {
    return 0x9E;  // U+FF1E
  }
  if (c == '&' && (ChatSafe_IsAsciiLetter(next) || next == '#')) {
    return 0x86;  // U+FF06
  }
  return 0;
}

/**
 * Writes a safe copy of `input` into `output` (see the top of the file).
 * Returns the number of bytes written, not counting the ending zero.
 */
stock int ChatSafe_Text(const char[] input, char[] output, int maxlen) {
  if (maxlen <= 0) {
    return 0;
  }
  int o = 0;
  int i = 0;
  int marks = 0;
  while (input[i] != 0) {
    int b = input[i] & 0xFF;
    int len = ChatSafe_SeqLen(b);
    if (len == 0) {
      i++;  // a byte that cannot start a character
      continue;
    }
    // Every following byte must be 10xxxxxx; a cut-off character is dropped.
    bool ok = true;
    int cp = (len == 1) ? b : (len == 2 ? (b & 0x1F) : (len == 3 ? (b & 0x0F) : (b & 0x07)));
    for (int k = 1; k < len; k++) {
      int c = input[i + k] & 0xFF;
      if (c == 0 || (c & 0xC0) != 0x80) {
        ok = false;
        break;
      }
      cp = (cp << 6) | (c & 0x3F);
    }
    if (!ok) {
      i++;
      continue;
    }
    // Overlong forms and UTF-16 halves are not real characters.
    if ((len == 3 && cp < 0x800) || (len == 4 && (cp < 0x10000 || cp > 0x10FFFF)) ||
        (cp >= 0xD800 && cp <= 0xDFFF)) {
      i += len;
      continue;
    }
    if (len == 1 && (cp < 0x20 || cp == 0x7F)) {
      i++;  // colour codes, new lines, tabs and other control bytes
      continue;
    }
    if (ChatSafe_IsBad(cp)) {
      i += len;
      continue;
    }
    if (ChatSafe_IsMark(cp)) {
      if (marks >= CHATSAFE_MAX_MARKS) {
        i += len;
        continue;
      }
      marks++;
    } else {
      marks = 0;
    }
    int wide = (len == 1) ? ChatSafe_WideFor(cp, input[i + 1] & 0xFF) : 0;
    if (wide != 0) {
      // Full-width stand-in: % before a letter, <, >, & before a letter or #.
      if (o + 3 > maxlen - 1) {
        break;
      }
      output[o++] = 0xEF;
      output[o++] = 0xBC;
      output[o++] = wide;
      i++;
      continue;
    }
    if (o + len > maxlen - 1) {
      break;  // never half a character at the end
    }
    for (int k = 0; k < len; k++) {
      output[o++] = input[i + k];
    }
    i += len;
  }
  output[o] = 0;
  return o;
}
