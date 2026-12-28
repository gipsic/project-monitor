"""Answers the claude-usage calls the app makes. Usage: mock_claude_usage.py PORT_FILE CONFIG_DIR"""
import http.server, json, os, sys, urllib.parse
port_file, config = sys.argv[1:3]
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        u = urllib.parse.urlparse(self.path); q = dict(urllib.parse.parse_qsl(u.query))
        body = {
            "/api/accounts": [{"id": "default", "label": "Default", "configDir": config}],
            "/api/limits": {"windows": {
                "seven_day": {"label": "Weekly", "utilization": 29.4, "pace": 41.8, "resetsAt": 2000, "exhaustAt": None, "stale": False},
                "five_hour": {"label": "Session", "utilization": 91, "resetsAt": 1000, "exhaustAt": 500, "stale": False},
                "unknown": {"label": "No data", "utilization": None}}},
            "/api/breakdown": [{"name": "s1", "cost": 2}, {"name": "s2", "cost": 3}, {"name": "gone", "cost": 1}]
                if (q.get("by"), q.get("account")) == ("session", "default") else None,
        }.get(u.path)
        self.send_response(200 if body else 404); self.end_headers(); self.wfile.write(json.dumps(body).encode())
    def log_message(self, *a): pass
s = http.server.HTTPServer(("127.0.0.1", 0), H)
with open(port_file + ".tmp", "w") as f: f.write(str(s.server_port))
os.rename(port_file + ".tmp", port_file)
s.serve_forever()
