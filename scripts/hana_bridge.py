#!/usr/bin/env python3
# hana_bridge.py
# Gridex
#
# Long-running Python subprocess that exposes SAP HANA access via hdbcli
# using PEP 249 (DB-API 2.0) compliant interface.
# Reads JSON commands from stdin, writes JSON responses to stdout.
# newline-delimited JSON (NDJSON) protocol.

import sys
import json
from typing import Any, Optional

try:
    import hdbcli
    from hdbcli import dbapi
except ImportError:
    print(json.dumps({"status": "error", "message": "hdbcli not installed. Run: pip install hdbcli"}))
    sys.exit(1)


class HanaBridge:
    """Manages a single HANA connection and executes commands via hdbcli."""

    def __init__(self):
        self.connection: Optional[dbapi.Connection] = None
        self.cursor = None

    # ---- Connection Lifecycle ----

    def do_connect(self, params: dict) -> dict:
        """Establish a connection to SAP HANA."""
        if self.connection is not None and self.connection.is_connected():
            return {"status": "error", "message": "Already connected"}

        try:
            host = params["host"]
            port = int(params["port"])
            user = params["user"]
            password = params["password"]
            database = params.get("database")

            self.connection = dbapi.connect(
                address=host,
                port=port,
                user=user,
                password=password,
                database=database
            )
            self.cursor = self.connection.cursor()
            return {"status": "ok", "message": "Connected"}
        except KeyError as e:
            return {"status": "error", "message": f"Missing required parameter: {e}"}
        except Exception as e:
            return {"status": "error", "message": str(e)}

    def do_disconnect(self, params: dict) -> dict:
        """Close the HANA connection."""
        try:
            if self.cursor:
                self.cursor.close()
                self.cursor = None
            if self.connection:
                self.connection.close()
                self.connection = None
            return {"status": "ok"}
        except Exception as e:
            return {"status": "error", "message": str(e)}

    # ---- Query Execution ----

    def do_execute(self, params: dict) -> dict:
        """Execute a SQL statement."""
        if self.connection is None or not self.connection.is_connected():
            return {"status": "error", "message": "Not connected"}

        sql = params.get("sql", "")
        if not sql:
            return {"status": "error", "message": "No SQL provided"}

        try:
            cursor = self.connection.cursor()
            cursor.execute(sql)

            # Fetch all rows
            rows = cursor.fetchall()
            columns = [desc[0] for desc in cursor.description] if cursor.description else []

            result = {
                "status": "ok",
                "columns": columns,
                "rows": [list(row) for row in rows],
                "row_count": len(rows)
            }
            cursor.close()
            return result
        except Exception as e:
            return {"status": "error", "message": str(e)}

    def do_cursor_description(self, params: dict) -> dict:
        """Return the cursor description (column metadata)."""
        if self.cursor is None:
            return {"status": "error", "message": "No active cursor"}

        try:
            if self.cursor.description is None:
                return {"status": "ok", "description": []}

            description = []
            for desc in self.cursor.description:
                description.append({
                    "name": desc[0],
                    "type_code": desc[1],
                    "display_size": desc[2],
                    "internal_size": desc[3],
                    "precision": desc[4],
                    "scale": desc[5],
                    "null_ok": desc[6]
                })
            return {"status": "ok", "description": description}
        except Exception as e:
            return {"status": "error", "message": str(e)}

    # ---- Ping ----

    def do_ping(self, params: dict) -> dict:
        """Health-check command."""
        if self.connection is not None and self.connection.is_connected():
            return {"status": "ok", "connected": True}
        return {"status": "ok", "connected": False}


# ---- Main Loop ----

def main():
    bridge = HanaBridge()

    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue

        try:
            command = json.loads(line)
        except json.JSONDecodeError as e:
            response = {"status": "error", "message": f"Invalid JSON: {e}"}
            print(json.dumps(response), flush=True)
            continue

        cmd_type = command.get("command", "")
        cmd_id = command.get("id", 0)

        handler_map = {
            "connect": bridge.do_connect,
            "disconnect": bridge.do_disconnect,
            "execute": bridge.do_execute,
            "cursor_description": bridge.do_cursor_description,
            "ping": bridge.do_ping,
        }

        handler = handler_map.get(cmd_type)
        if handler is None:
            response = {"status": "error", "message": f"Unknown command: {cmd_type}"}
        else:
            params = {k: v for k, v in command.items() if k not in ("command", "id")}
            response = handler(params)

        response["id"] = cmd_id
        print(json.dumps(response), flush=True)


if __name__ == "__main__":
    main()
