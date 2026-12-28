"""Answers the two Docker API calls the app makes. Usage: mock_docker.py SOCKET NAME WORKDIR"""
import json, os, socketserver, sys
sock, name, workdir = sys.argv[1:4]
tick = 0
class H(socketserver.StreamRequestHandler):
    def handle(self):
        global tick
        path = self.rfile.readline().split()[1].decode()
        while self.rfile.readline().strip(): pass
        if path == "/containers/json":
            body = [{"Id": name, "Names": ["/" + name], "Labels": {"com.docker.compose.project.working_dir": workdir}}]
        else:
            tick += 1   # each read: 2 of 4 CPUs busy
            body = {"cpu_stats": {"cpu_usage": {"total_usage": tick * 500}, "system_cpu_usage": tick * 1000, "online_cpus": 4},
                    "blkio_stats": {"io_service_bytes_recursive": [{"op": "read", "value": tick * 10**6}, {"op": "write", "value": tick * 10**6}, {"op": "discard", "value": tick * 10**12}]},
                    "memory_stats": {"usage": 300, "stats": {"inactive_file": 100}}}
        self.wfile.write(b"HTTP/1.0 200 OK\r\n\r\n" + json.dumps(body).encode())
socketserver.UnixStreamServer(sock, H).serve_forever()
