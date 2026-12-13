// Raised whenever the JSON view of a room changes shape, so a dashboard page
// that was loaded before the change can say it is out of date and not just
// break. (It lives in its own file because a Worker's entry module may only
// export handlers and classes.)
export const JSON_FORMAT = 2;
