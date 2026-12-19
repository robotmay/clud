import http.server
import importlib.machinery
import importlib.util
import io
import json
import os
import sys
import threading
import unittest
from contextlib import redirect_stdout


CLI_PATH = os.path.abspath(
    os.path.join(os.path.dirname(__file__), "..", "..", "bin", "clud-upload")
)


def load_cli_module():
    loader = importlib.machinery.SourceFileLoader("clud_upload_mod", CLI_PATH)
    spec = importlib.util.spec_from_loader("clud_upload_mod", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


clud_cli = load_cli_module()


class MockServerHandler(http.server.BaseHTTPRequestHandler):
    routes = []
    requests = []

    def log_message(self, format, *args):
        pass

    def _read_json_body(self):
        length = int(self.headers.get("Content-Length", "0") or 0)
        if length == 0:
            return None
        raw = self.rfile.read(length).decode("utf-8")
        return json.loads(raw)

    def _handle(self, method):
        body = self._read_json_body()
        MockServerHandler.requests.append((method, self.path, body))
        for r_method, r_path, status, resp_obj in MockServerHandler.routes:
            if r_method == method and r_path == self.path:
                payload = json.dumps(resp_obj).encode("utf-8")
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)
                return
        self.send_response(404)
        self.end_headers()
        self.wfile.write(b'{"error":"not_found"}')

    def do_GET(self):
        self._handle("GET")

    def do_POST(self):
        self._handle("POST")

    def do_PATCH(self):
        self._handle("PATCH")

    def do_DELETE(self):
        self._handle("DELETE")


class CludUploadCliTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), MockServerHandler)
        cls.base_url = f"http://127.0.0.1:{cls.server.server_port}"
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()

    def setUp(self):
        MockServerHandler.requests = []
        MockServerHandler.routes = []

    def run_cli(self, argv):
        old_argv = sys.argv
        buf = io.StringIO()
        try:
            sys.argv = ["clud-upload", "--url", self.base_url, "--token", "clud_test_tok"] + argv
            with redirect_stdout(buf):
                clud_cli.main()
            return buf.getvalue()
        finally:
            sys.argv = old_argv

    def test_maybe_inject_upload_subcommand_preserves_folder(self):
        self.assertEqual(
            clud_cli.maybe_inject_upload_subcommand(["folder", "set", "releases", "--app-builds"]),
            ["folder", "set", "releases", "--app-builds"],
        )
        self.assertEqual(
            clud_cli.maybe_inject_upload_subcommand(["--url", "https://x.test", "folder", "show", "a"]),
            ["--url", "https://x.test", "folder", "show", "a"],
        )
        self.assertEqual(
            clud_cli.maybe_inject_upload_subcommand(["./app.dmg", "releases/app.dmg"]),
            ["upload", "./app.dmg", "releases/app.dmg"],
        )

    def test_folder_set_show_pin_unpin_and_links(self):
        folder_obj = {
            "id": "folder-1",
            "name": "my-app",
            "path": "releases/my-app",
            "is_public": False,
            "page_enabled": True,
            "app_builds": True,
            "page_title": "My App",
            "page_description": None,
            "pinned_file_id": None,
            "pinned_subfolder_id": None,
            "page_url": f"{self.base_url}/releases/my-app",
            "latest_url": f"{self.base_url}/releases/my-app/latest",
        }
        link_obj = {
            "id": "flink-1",
            "token": "tok123",
            "url": f"{self.base_url}/s/tok123",
            "latest_url": f"{self.base_url}/s/tok123/latest",
            "label": "Beta",
            "password_protected": False,
            "expires_at": None,
            "max_downloads": 5,
            "download_count": 1,
            "revoked_at": None,
        }

        MockServerHandler.routes = [
            ("PATCH", "/api/v1/folders/releases/my-app", 200, {"folder": folder_obj, "share_links": []}),
            ("GET", "/api/v1/folders/releases/my-app", 200, {"folder": folder_obj, "share_links": [link_obj]}),
            (
                "GET",
                "/api/v1/files/releases/my-app",
                200,
                {
                    "type": "folder",
                    "folder": folder_obj,
                    "folders": [{"id": "sub-1", "name": "1.0.0", "path": "releases/my-app/1.0.0", "page_enabled": True, "app_builds": True}],
                    "files": [{"id": "file-1", "filename": "MyApp-1.0.dmg", "path": "releases/my-app/MyApp-1.0.dmg", "size_bytes": 100, "download_url": "http://dl"}],
                },
            ),
            ("POST", "/api/v1/folders/folder-1/links", 201, {"link": link_obj}),
            ("DELETE", "/api/v1/folder-links/flink-1", 200, {"status": "revoked"}),
        ]

        out_set = self.run_cli([
            "folder", "set", "releases/my-app",
            "--page", "--app-builds", "--title", "My App", "--create",
        ])
        self.assertIn("app_builds:         yes", out_set)
        self.assertEqual(
            MockServerHandler.requests[-1],
            (
                "PATCH",
                "/api/v1/folders/releases/my-app",
                {
                    "page_enabled": True,
                    "app_builds": True,
                    "page_title": "My App",
                    "create_if_missing": True,
                },
            ),
        )

        # Pin a subfolder by name
        self.run_cli(["folder", "set", "releases/my-app", "--pin", "1.0.0"])
        self.assertEqual(
            MockServerHandler.requests[-1],
            (
                "PATCH",
                "/api/v1/folders/releases/my-app",
                {"pinned_subfolder_id": "sub-1", "pinned_file_id": None},
            ),
        )

        # Pin a file by filename
        self.run_cli(["folder", "set", "releases/my-app", "--pin", "MyApp-1.0.dmg"])
        self.assertEqual(
            MockServerHandler.requests[-1],
            (
                "PATCH",
                "/api/v1/folders/releases/my-app",
                {"pinned_file_id": "file-1", "pinned_subfolder_id": None},
            ),
        )

        # Unpin
        self.run_cli(["folder", "set", "releases/my-app", "--unpin"])
        self.assertEqual(
            MockServerHandler.requests[-1],
            (
                "PATCH",
                "/api/v1/folders/releases/my-app",
                {"pinned_file_id": None, "pinned_subfolder_id": None},
            ),
        )

        # Show, link, links, revoke-link, ls tags, and `link` on a folder
        out_show = self.run_cli(["folder", "show", "releases/my-app"])
        self.assertIn("active_links:       1", out_show)
        self.assertIn("label=Beta", out_show)

        out_link = self.run_cli(["folder", "link", "releases/my-app", "--label", "Beta", "--max-downloads", "5"])
        self.assertEqual(out_link.strip(), link_obj["url"])

        out_links = self.run_cli(["folder", "links", "releases/my-app"])
        self.assertIn("flink-1", out_links)

        out_rev = self.run_cli(["folder", "revoke-link", "flink-1"])
        self.assertIn("Revoked folder link flink-1", out_rev)

        out_ls = self.run_cli(["ls", "releases/my-app"])
        self.assertIn("releases/my-app/1.0.0/  [page, app-builds]", out_ls)

        out_direct_link = self.run_cli(["link", "releases/my-app"])
        self.assertEqual(out_direct_link.strip(), link_obj["url"])


if __name__ == "__main__":
    unittest.main()
