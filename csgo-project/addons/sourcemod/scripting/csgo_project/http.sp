/**
 * HTTP through SteamWorks, and the text escaping for the JSON that is sent.
 */

/**
 * True when the SteamWorks extension is loaded, so its HTTP natives can be
 * called. The plugin is built against SteamWorks.inc but the extension is
 * optional, and calling one of its natives while it is missing is a runtime
 * error that stops whatever called it half way through.
 */
stock bool Http_Available() {
  return GetFeatureStatus(FeatureType_Native, "SteamWorks_SendHTTPRequest") == FeatureStatus_Available;
}

#if defined _SteamWorks_Included
/**
 * Sends a SteamWorks HTTP request. When SteamWorks refuses the send, the
 * completion callback never runs, so nothing would ever close the request
 * or the context handle riding on it and both would leak for the life of
 * the server. They are closed here instead, and false tells the caller to
 * fall back.
 */
stock bool Http_Send(Handle request, const char[] what, Handle context = null) {
  if (SteamWorks_SendHTTPRequest(request)) {
    return true;
  }
  LogError("HTTP request (%s) could not be sent - SteamWorks refused it. Dropped.", what);
  delete context;
  delete request;
  return false;
}
#endif

stock void Http_JsonEscape(const char[] input, char[] output, int maxlen) {
  int len = strlen(input);
  int pos = 0;
  for (int i = 0; i < len && pos < maxlen - 2; i++) {
    int c = input[i];
    if (c == '"' || c == '\\') {
      output[pos++] = '\\';
      output[pos++] = c;
    } else if (c == '\n' || c == '\r' || c == '\t') {
      output[pos++] = ' ';
    } else if (c < 0 || c >= 32) {
      output[pos++] = c;  // other control characters are dropped
    }
  }
  output[pos] = '\0';
}
