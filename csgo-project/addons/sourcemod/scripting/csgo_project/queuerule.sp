// Pure rules for the result queue's light entries (a !report and "recording
// finished", 23 Dec 2026). No SourceMod natives here, so the offline test
// (tools\chatsafe-test, queuerule_test) can run it.

#if defined _queuerule_included
#endinput
#endif
#define _queuerule_included

#define QUEUERULE_ARRIVED_WAITING -2  // arrived mid-round: taken out of the file when quiet

#define QSTEP_SKIP  0  // nothing to do this tick
#define QSTEP_FREE  1  // it arrived earlier: take it out of the file now
#define QSTEP_FIRST 2  // its first send, held back from mid-round
#define QSTEP_RETRY 3  // send it again

/**
 * What the queue timer does with one entry this tick. nextAt is 0 while it
 * is on its way, a time to send again, 1 for a light entry held back from
 * mid-round, or QUEUERULE_ARRIVED_WAITING.
 */
stock int QueueRule_Step(bool light, bool quiet, int nextAt, int tries, int now) {
  if (nextAt == 0) {
    return QSTEP_SKIP;
  }
  if (nextAt == QUEUERULE_ARRIVED_WAITING) {
    return quiet ? QSTEP_FREE : QSTEP_SKIP;
  }
  if (now < nextAt) {
    return QSTEP_SKIP;
  }
  if (light && !quiet) {
    return QSTEP_SKIP;  // waits for the round to end (the timer tries to save it first)
  }
  if (light && tries == 1 && nextAt == 1) {
    return QSTEP_FIRST;
  }
  return QSTEP_RETRY;
}

/** Copies the value of "ref": "..." out of a report body. False if there is none. */
stock bool QueueRule_FindRef(const char[] body, char[] ref, int maxlen) {
  char key[] = "\"ref\": \"";
  int keyLen = 0;
  while (key[keyLen] != '\0') {
    keyLen++;
  }
  ref[0] = '\0';
  for (int at = 0; body[at] != '\0'; at++) {
    int k = 0;
    while (k < keyLen && body[at + k] == key[k]) {
      k++;
    }
    if (k < keyLen) {
      continue;
    }
    int len = 0;
    int i = at + keyLen;
    while (body[i] != '\0' && body[i] != '"') {
      if (len >= maxlen - 1) {
        ref[0] = '\0';
        return false;  // too long to be one of ours
      }
      ref[len++] = body[i++];
    }
    ref[len] = '\0';
    return body[i] == '"' && len > 0;
  }
  return false;
}
