"""Google desktop authorization and the Sheets API for Library Records."""

import base64
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import re
import secrets
import ssl
from threading import Thread
from time import monotonic
from urllib.error import HTTPError, URLError
from urllib.parse import parse_qs, urlencode, urlsplit
from urllib.request import Request, urlopen


TOKEN_URL = "https://oauth2.googleapis.com/token"
SCOPE = "https://www.googleapis.com/auth/spreadsheets"


def google_json(url, *, data=None, headers=None, token_request=False):
    try:
        import certifi
    except ImportError:
        context = ssl.create_default_context()
    else:
        context = ssl.create_default_context(cafile=certifi.where())
    try:
        with urlopen(Request(url, data=data, headers=headers or {}), timeout=30, context=context) as response:
            return json.load(response)
    except HTTPError as error:
        if token_request and error.code in (400, 401):
            message = "Google authorization was rejected. Connect again with a valid Desktop OAuth client."
        elif error.code == 403:
            message = "Google denied access. Check that the Sheets API is enabled and the account can edit the freezer sheet."
        elif error.code == 404:
            message = "Google could not find the Freezer Strain List for this account."
        elif error.code == 400:
            message = "Google Sheets rejected the update. Check the destination tab and its validation or protected ranges."
        else:
            message = f"Google returned HTTP {error.code}. Try again."
        raise ValueError(message) from None
    except (URLError, TimeoutError):
        raise ValueError("Could not reach Google. Check the connection and try again.") from None


def exchange(client, **params):
    payload = {"client_id": client["clientID"], "client_secret": client["clientSecret"], **params}
    return google_json(TOKEN_URL, data=urlencode(payload).encode(),
                       headers={"Content-Type": "application/x-www-form-urlencoded"}, token_request=True)


class Authorization:
    def __init__(self, configuration):
        try:
            installed = json.loads(configuration)["installed"]
            client_id = installed["client_id"]
            secret = installed["client_secret"]
            if not isinstance(client_id, str) or not client_id.endswith(".apps.googleusercontent.com"):
                raise ValueError
            if not isinstance(secret, str) or not secret:
                raise ValueError
        except (ValueError, KeyError, TypeError):
            raise ValueError("Choose the JSON credentials for a Google OAuth Desktop app.") from None

        self.client = {"clientID": client_id, "clientSecret": secret}
        self.verifier = secrets.token_urlsafe(48)
        self.state = secrets.token_urlsafe(32)
        self.result = None
        self.expires = monotonic() + 300
        flow = self

        class Callback(BaseHTTPRequestHandler):
            def do_GET(self):
                target = urlsplit(self.path)
                query = parse_qs(target.query)
                code, = query.get("code", [None])[:1]
                error, = query.get("error", [None])[:1]
                valid = (target.path == "/oauth2callback" and
                         secrets.compare_digest(query.get("state", [""])[0], flow.state) and (code or error))
                if not valid:
                    self.send_error(400)
                    return
                flow.result = (code, error)
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.end_headers()
                self.wfile.write(b"<!doctype html><title>Main Hub</title><p>Return to Main Hub to finish connecting.</p>")

            def log_message(self, *_):
                pass

        self.server = HTTPServer(("127.0.0.1", 0), Callback)
        self.server.timeout = 0.5
        self.redirect = f"http://127.0.0.1:{self.server.server_port}/oauth2callback"
        self.closed = False
        Thread(target=self.listen, daemon=True).start()

    def listen(self):
        try:
            while self.result is None and not self.closed and monotonic() < self.expires:
                self.server.handle_request()
        finally:
            self.server.server_close()

    def url(self):
        challenge = base64.urlsafe_b64encode(sha256(self.verifier.encode()).digest()).decode().rstrip("=")
        params = {"client_id": self.client["clientID"], "redirect_uri": self.redirect,
                  "response_type": "code", "scope": SCOPE, "access_type": "offline", "prompt": "consent",
                  "state": self.state, "code_challenge": challenge, "code_challenge_method": "S256"}
        return "https://accounts.google.com/o/oauth2/v2/auth?" + urlencode(params)

    def finish(self):
        if monotonic() >= self.expires:
            raise ValueError("Google sign-in timed out. Start the connection again.")
        if self.result is None:
            return None
        code, error = self.result
        if error:
            raise ValueError("Google sign-in was canceled or access was denied.")
        token = exchange(self.client, code=code, code_verifier=self.verifier, redirect_uri=self.redirect,
                         grant_type="authorization_code").get("refresh_token")
        if not token:
            raise ValueError("Google did not grant continuing access. Connect again and approve Sheets access.")
        return {**self.client, "refreshToken": token}

    def close(self):
        self.closed = True


class GoogleSheets:
    def __init__(self, credentials, spreadsheet_id):
        if not re.fullmatch(r"[A-Za-z0-9_-]+", spreadsheet_id):
            raise ValueError("Set your spreadsheet ID in .main_hub_library/google-spreadsheet-id and reopen the workspace.")
        self.api = f"https://sheets.googleapis.com/v4/spreadsheets/{spreadsheet_id}"
        if not all(isinstance(credentials.get(key), str) and credentials[key]
                   for key in ("clientID", "clientSecret", "refreshToken")):
            raise ValueError("Connect a Google account before syncing.")
        response = exchange(credentials, refresh_token=credentials["refreshToken"], grant_type="refresh_token")
        self.headers = {"Authorization": "Bearer " + response["access_token"],
                        "Content-Type": "application/json"}

    def snapshot(self, titles):
        query = [("fields", "sheets(properties(sheetId,title,sheetType,gridProperties(rowCount,columnCount)))")]
        book = google_json(self.api + "?" + urlencode(query), headers=self.headers)
        ranges = [("'" + entry["properties"]["title"].replace("'", "''") + "'")
                  for entry in book.get("sheets", [])
                  if entry["properties"]["title"].casefold() in titles
                  and entry["properties"].get("sheetType", "GRID") == "GRID"]
        if not ranges:
            raise ValueError("The Freezer Strain List has no supported catalog tabs.")
        # Cell coordinates, typed values, and formula authorship must survive the read.
        fields = ("sheets(properties(sheetId,title,gridProperties(rowCount,columnCount)),tables(tableId,range),"
                  "data(startRow,startColumn,rowData(values(userEnteredValue,effectiveValue,"
                  "effectiveFormat(numberFormat),textFormatRuns))))")
        query = [("fields", fields), *(("ranges", area) for area in ranges)]
        return google_json(self.api + "?" + urlencode(query), headers=self.headers)

    def write(self, requests):
        if requests:
            body = json.dumps({"requests": requests}, ensure_ascii=False, allow_nan=False).encode()
            google_json(self.api + ":batchUpdate", data=body, headers=self.headers)
