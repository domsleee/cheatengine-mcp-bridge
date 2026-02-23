import sys
import os
import json
import struct
import time
import threading
import traceback
from typing import Optional

import win32file
import win32pipe
import pywintypes
from mcp.server.fastmcp import FastMCP

# Helper to format results as proper JSON strings for MCP tools
def format_result(result):
    """Format CE Bridge result as a proper JSON string for AI consumption."""
    if isinstance(result, dict):
        return json.dumps(result, indent=None, ensure_ascii=False)
    elif isinstance(result, str):
        return result  # Already a string
    else:
        return json.dumps(result)

# ============================================================================
# CONFIGURATION
# ============================================================================

PIPE_NAME = r"\\.\pipe\CE_MCP_Bridge_v99"
MCP_SERVER_NAME = "cheatengine"

DEFAULT_COMMAND_TIMEOUT = 30.0
SLOW_COMMAND_TIMEOUTS = {
    "generate_signature": 120.0,
    "scan_all": 60.0,
    "aob_scan": 60.0,
    "search_string": 60.0,
    "dissect_structure": 45.0,
    "find_references": 60.0,
    "find_call_references": 60.0,
    "analyze_function": 45.0,
}

# ============================================================================
# CE BRIDGE CLIENT (uses CE's built-in openLuaServer)
# ============================================================================

class CEBridgeClient:
    """Connects to CE's openLuaServer pipe and calls executeCommand via Command 3."""

    def __init__(self):
        self.handle = None
        self._lock = threading.Lock()
        self._deadline = None

    def _read_exact(self, n):
        """Read exactly n bytes from pipe, with deadline-based timeout via polling."""
        data = b""
        while len(data) < n:
            if self._deadline and time.monotonic() > self._deadline:
                raise TimeoutError("Pipe read timed out")
            _, avail, _ = win32pipe.PeekNamedPipe(self.handle, 0)
            if avail > 0:
                _, chunk = win32file.ReadFile(self.handle, min(avail, n - len(data)))
                data += bytes(chunk)
            else:
                time.sleep(0.01)
        return data

    def _read_typed_value(self):
        """Read a typed return value from Command 3 response."""
        vtype = self._read_exact(1)[0]
        if vtype == 0:    # nil
            return None
        elif vtype == 1:  # boolean
            return self._read_exact(1)[0] != 0
        elif vtype == 2:  # int32
            return struct.unpack("<i", self._read_exact(4))[0]
        elif vtype == 3:  # int64
            return struct.unpack("<q", self._read_exact(8))[0]
        elif vtype == 4:  # double
            return struct.unpack("<d", self._read_exact(8))[0]
        elif vtype == 5:  # string
            slen = struct.unpack("<H", self._read_exact(2))[0]
            return self._read_exact(slen).decode('utf-8')
        return None

    def connect(self):
        """Connect to CE's openLuaServer pipe."""
        self.close()
        try:
            self.handle = win32file.CreateFile(
                PIPE_NAME,
                win32file.GENERIC_READ | win32file.GENERIC_WRITE,
                0, None,
                win32file.OPEN_EXISTING,
                0, None
            )
            return True
        except pywintypes.error:
            self.handle = None
            return False

    def _call_function_sync(self, func_name, str_param):
        """Call a CE Lua function via Command 3 with one string param, expect one string return."""
        # Command 3: ExecuteLuaFunction
        name_bytes = func_name.encode('utf-8')
        param_bytes = str_param.encode('utf-8')

        payload = struct.pack("<bb", 3, 0)                          # cmd=3, async=0
        payload += struct.pack("<i", 0)                             # funcref=0 (use name)
        payload += struct.pack("<H", len(name_bytes)) + name_bytes  # function name
        payload += struct.pack("<b", 1)                             # 1 parameter
        payload += struct.pack("<b", 5)                             # param type = string
        payload += struct.pack("<H", len(param_bytes)) + param_bytes # param value
        payload += struct.pack("<b", 1)                             # expect 1 return

        win32file.WriteFile(self.handle, payload)

        # Read response
        actual_count = self._read_exact(1)[0]
        if actual_count >= 1:
            return self._read_typed_value()
        return None

    def call_function(self, func_name, str_param, timeout=DEFAULT_COMMAND_TIMEOUT):
        """Call a CE Lua function with a timeout via non-blocking pipe polling."""
        self._deadline = time.monotonic() + timeout
        try:
            return self._call_function_sync(func_name, str_param)
        except TimeoutError:
            self.close()
            raise TimeoutError(
                f"Command timed out after {timeout}s (function: {func_name}). "
                f"The pipe was closed to recover. Next call will auto-reconnect."
            )
        finally:
            self._deadline = None

    def _resolve_timeout(self, method, params):
        timeout = SLOW_COMMAND_TIMEOUTS.get(method, DEFAULT_COMMAND_TIMEOUT)
        if isinstance(params, dict):
            timeout_ms = params.get("timeout_ms")
            if timeout_ms is not None:
                try:
                    timeout_seconds = float(timeout_ms) / 1000.0
                    if timeout_seconds > 0:
                        timeout_seconds = max(0.1, min(timeout_seconds, 300.0))
                        # Keep client timeout slightly above bridge-side timeout.
                        timeout = max(timeout, timeout_seconds + 2.0)
                except (TypeError, ValueError):
                    pass
        return timeout

    def send_command(self, method, params=None):
        """Send JSON-RPC command to CE via openLuaServer's executeCommand."""
        timeout = self._resolve_timeout(method, params)

        with self._lock:
            max_retries = 2
            last_error = None

            for attempt in range(max_retries):
                if not self.handle:
                    if not self.connect():
                        raise ConnectionError(
                            "Cheat Engine not connected. Run openLuaServer('CE_MCP_Bridge_v99') in CE."
                        )

                request = {
                    "jsonrpc": "2.0",
                    "method": method,
                    "params": params or {},
                    "id": int(time.time() * 1000)
                }

                try:
                    result_str = self.call_function("executeCommand", json.dumps(request), timeout=timeout)

                    if result_str is None:
                        self.close()
                        last_error = ConnectionError("CE returned nil")
                        continue

                    response = json.loads(result_str)

                    if 'error' in response:
                        return {"success": False, "error": str(response['error'])}
                    if 'result' in response:
                        return response['result']
                    return response

                except TimeoutError:
                    return {
                        "success": False,
                        "error": (
                            f"Command '{method}' timed out after {timeout}s. "
                            "Pass params.timeout_ms (milliseconds, max 300000) to extend command timeouts. "
                            "The connection was reset and will auto-reconnect on next call."
                        ),
                    }
                except pywintypes.error as e:
                    self.close()
                    last_error = ConnectionError(f"Pipe communication failed: {e}")
                    if attempt < max_retries - 1:
                        continue
                except (json.JSONDecodeError, UnicodeDecodeError) as e:
                    self.close()
                    last_error = ConnectionError(f"Invalid response from CE: {e}")
                    if attempt < max_retries - 1:
                        continue

            if last_error:
                raise last_error
            raise ConnectionError("Unknown communication error")

    def close(self):
        if self.handle:
            try:
                win32file.CloseHandle(self.handle)
            except:
                pass
            self.handle = None

ce_client = CEBridgeClient()

# ============================================================================
# MCP SERVER - v11 IMPLEMENTATION
# ============================================================================

mcp = FastMCP(MCP_SERVER_NAME)

# --- PROCESS & MODULES ---

@mcp.tool()
def get_process_info() -> str:
    """Get current process ID, name, modules count and architecture."""
    return format_result(ce_client.send_command("get_process_info"))

@mcp.tool()
def enum_modules() -> str:
    """List all loaded modules (DLLs) with their base addresses and sizes."""
    return format_result(ce_client.send_command("enum_modules"))

@mcp.tool()
def get_thread_list() -> str:
    """Get list of threads in the attached process."""
    return format_result(ce_client.send_command("get_thread_list"))

@mcp.tool()
def get_symbol_address(symbol: str) -> str:
    """Resolve a symbol name (e.g., 'Engine.GameEngine') to an address."""
    return format_result(ce_client.send_command("get_symbol_address", {"symbol": symbol}))

@mcp.tool()
def get_address_info(address: str, include_modules: bool = True, include_symbols: bool = True, include_sections: bool = False) -> str:
    """Get symbolic name and module info for an address (Reverse of get_symbol_address)."""
    return format_result(ce_client.send_command("get_address_info", {
        "address": address,
        "include_modules": include_modules,
        "include_symbols": include_symbols,
        "include_sections": include_sections
    }))

@mcp.tool()
def get_rtti_classname(address: str) -> str:
    """Try to identify the class name of an object at address using Run-Time Type Information."""
    return format_result(ce_client.send_command("get_rtti_classname", {"address": address}))

# --- MEMORY READING ---

@mcp.tool()
def read_memory(address: str, size: int = 256) -> str:
    """Read raw bytes from memory."""
    return format_result(ce_client.send_command("read_memory", {"address": address, "size": size}))

@mcp.tool()
def read_integer(address: str, type: str = "dword") -> str:
    """Read a number from memory. Types: byte, word, dword, qword, float, double."""
    return format_result(ce_client.send_command("read_integer", {"address": address, "type": type}))

@mcp.tool()
def read_string(address: str, max_length: int = 256, wide: bool = False) -> str:
    """Read a string from memory (ASCII or Wide/UTF-16)."""
    return format_result(ce_client.send_command("read_string", {"address": address, "max_length": max_length, "wide": wide}))

@mcp.tool()
def read_pointer(address: str, offsets: list[int] = None) -> str:
    """Read a pointer chain. Returns the final address and value."""
    if offsets:
        return format_result(ce_client.send_command("read_pointer_chain", {"base": address, "offsets": offsets}))
    else:
        return format_result(ce_client.send_command("read_pointer_chain", {"base": address, "offsets": [0]}))

@mcp.tool()
def read_pointer_chain(base: str, offsets: list[int]) -> str:
    """Follow a multi-level pointer chain and return analysis of every step."""
    return format_result(ce_client.send_command("read_pointer_chain", {"base": base, "offsets": offsets}))

@mcp.tool()
def checksum_memory(address: str, size: int) -> str:
    """Calculate MD5 checksum of a memory region to detect changes."""
    return format_result(ce_client.send_command("checksum_memory", {"address": address, "size": size}))

# --- SCANNING ---

@mcp.tool()
def scan_all(value: str, type: str = "exact", protection: str = "+W-C") -> str:
    """Unified Memory Scanner. Types: exact, string, array. Protection: +W-C (Writable, Not Copy-on-Write)."""
    return format_result(ce_client.send_command("scan_all", {"value": value, "type": type, "protection": protection}))

@mcp.tool()
def get_scan_results(max: int = 100) -> str:
    """Get results from the last 'scan_all' operation. Use 'max' to limit output."""
    return format_result(ce_client.send_command("get_scan_results", {"max": max}))

@mcp.tool()
def next_scan(value: str, scan_type: str = "exact") -> str:
    """Next scan to filter results. Types: exact, increased, decreased, changed, unchanged, bigger, smaller."""
    return format_result(ce_client.send_command("next_scan", {"value": value, "scan_type": scan_type}))

@mcp.tool()
def write_integer(address: str, value: int, type: str = "dword") -> str:
    """Write a number to memory. Types: byte, word, dword, qword, float, double."""
    return format_result(ce_client.send_command("write_integer", {"address": address, "value": value, "type": type}))

@mcp.tool()
def write_memory(address: str, bytes: list[int]) -> str:
    """Write raw bytes to memory."""
    return format_result(ce_client.send_command("write_memory", {"address": address, "bytes": bytes}))

@mcp.tool()
def write_string(address: str, value: str, wide: bool = False) -> str:
    """Write a string to memory (ASCII or Wide/UTF-16)."""
    return format_result(ce_client.send_command("write_string", {"address": address, "value": value, "wide": wide}))

@mcp.tool()
def aob_scan(pattern: str, protection: str = "+X", limit: int = 100) -> str:
    """Scan for an Array of Bytes (AOB) pattern. Example: '48 89 5C 24'."""
    return format_result(ce_client.send_command("aob_scan", {"pattern": pattern, "protection": protection, "limit": limit}))

@mcp.tool()
def search_string(string: str, wide: bool = False, limit: int = 100) -> str:
    """Quickly search for a text string in memory."""
    return format_result(ce_client.send_command("search_string", {"string": string, "wide": wide, "limit": limit}))

@mcp.tool()
def generate_signature(address: str) -> str:
    """Generate a unique AOB signature that can find this specific address again."""
    return format_result(ce_client.send_command("generate_signature", {"address": address}))

@mcp.tool()
def get_memory_regions(max: int = 100) -> str:
    """Get list of valid memory regions nearby common bases."""
    return format_result(ce_client.send_command("get_memory_regions", {"max": max}))

@mcp.tool()
def enum_memory_regions_full(max: int = 500) -> str:
    """Enumerate ALL memory regions in the process (Native EnumMemoryRegions)."""
    return format_result(ce_client.send_command("enum_memory_regions_full", {"max": max}))

# --- ANALYSIS & DISASSEMBLY ---

@mcp.tool()
def disassemble(address: str, count: int = 20) -> str:
    """Disassemble instructions starting at an address."""
    return format_result(ce_client.send_command("disassemble", {"address": address, "count": count}))

@mcp.tool()
def get_instruction_info(address: str) -> str:
    """Get detailed info about a single instruction (size, bytes, opcode)."""
    return format_result(ce_client.send_command("get_instruction_info", {"address": address}))

@mcp.tool()
def find_function_boundaries(address: str, max_search: int = 4096) -> str:
    """Attempt to find the start and end of a function containing the address."""
    return format_result(ce_client.send_command("find_function_boundaries", {"address": address, "max_search": max_search}))

@mcp.tool()
def analyze_function(address: str) -> str:
    """Analyze a function to find all CALL instructions output (calls made by this function)."""
    return format_result(ce_client.send_command("analyze_function", {"address": address}))

@mcp.tool()
def find_references(address: str, limit: int = 50) -> str:
    """Find instructions that access (reference) this address."""
    return format_result(ce_client.send_command("find_references", {"address": address, "limit": limit}))

@mcp.tool()
def find_call_references(function_address: str, limit: int = 100) -> str:
    """Find all locations that CALL this function."""
    return format_result(ce_client.send_command("find_call_references", {"address": function_address, "limit": limit}))

@mcp.tool()
def dissect_structure(address: str, size: int = 256) -> str:
    """Use CE's auto-guess feature to interpret memory at address as a structure."""
    return format_result(ce_client.send_command("dissect_structure", {"address": address, "size": size}))

# --- DEBUGGING & BREAKPOINTS ---

@mcp.tool()
def set_breakpoint(address: str, id: str = None, capture_registers: bool = True, capture_stack: bool = False, stack_depth: int = 16) -> str:
    """Set a hardware execution breakpoint. Non-breaking/Logging only."""
    return format_result(ce_client.send_command("set_breakpoint", {
        "address": address,
        "id": id,
        "capture_registers": capture_registers,
        "capture_stack": capture_stack,
        "stack_depth": stack_depth
    }))

@mcp.tool()
def set_data_breakpoint(address: str, id: str = None, access_type: str = "w", size: int = 4) -> str:
    """Set a hardware data breakpoint (watchpoint). Types: 'r' (read), 'w' (write), 'rw' (access)."""
    return format_result(ce_client.send_command("set_data_breakpoint", {
        "address": address,
        "id": id,
        "access_type": access_type,
        "size": size
    }))

@mcp.tool()
def remove_breakpoint(id: str) -> str:
    """Remove a breakpoint by its ID."""
    return format_result(ce_client.send_command("remove_breakpoint", {"id": id}))

@mcp.tool()
def list_breakpoints() -> str:
    """List all active breakpoints."""
    return format_result(ce_client.send_command("list_breakpoints"))

@mcp.tool()
def clear_all_breakpoints() -> str:
    """Remove ALL breakpoints."""
    return format_result(ce_client.send_command("clear_all_breakpoints"))

@mcp.tool()
def get_breakpoint_hits(id: str = None, clear: bool = False) -> str:
    """Get hits for a specific breakpoint ID (or all if None). Set clear=True to flush buffer."""
    return format_result(ce_client.send_command("get_breakpoint_hits", {"id": id, "clear": clear}))

# --- DBVM / HYPERVISOR TOOLS (Ring -1) ---

@mcp.tool()
def get_physical_address(address: str) -> str:
    """Translate Virtual Address to Physical Address (requires DBVM)."""
    return format_result(ce_client.send_command("get_physical_address", {"address": address}))

@mcp.tool()
def start_dbvm_watch(address: str, mode: str = "w", max_entries: int = 1000) -> str:
    """Start invisible DBVM hypervisor watch. Modes: 'w' (writes), 'r' (reads), 'x' (execute)."""
    return format_result(ce_client.send_command("start_dbvm_watch", {"address": address, "mode": mode, "max_entries": max_entries}))

@mcp.tool()
def stop_dbvm_watch(address: str) -> str:
    """Stop DBVM watch and return results."""
    return format_result(ce_client.send_command("stop_dbvm_watch", {"address": address}))

@mcp.tool()
def poll_dbvm_watch(address: str, max_results: int = 1000) -> str:
    """Poll DBVM watch logs WITHOUT stopping. Returns register state at each execution hit."""
    return format_result(ce_client.send_command("poll_dbvm_watch", {
        "address": address,
        "max_results": max_results
    }))

# --- SCRIPTING & CONTROL ---

@mcp.tool()
def evaluate_lua(code: str, timeout_ms: Optional[int] = None) -> str:
    """Execute arbitrary Lua code in Cheat Engine.

    Args:
      code: Lua source to execute.
      timeout_ms: Optional command timeout in milliseconds (100..300000 range after clamping).
                  Use this for long-running scripts; default bridge timeout is 10s.
    """
    params = {"code": code}
    if timeout_ms is not None:
        params["timeout_ms"] = timeout_ms
    return format_result(ce_client.send_command("evaluate_lua", params))

@mcp.tool()
def auto_assemble(script: str) -> str:
    """Run an AutoAssembler script (injection, code caves, etc)."""
    return format_result(ce_client.send_command("auto_assemble", {"script": script}))

@mcp.tool()
def ping() -> str:
    """Check connectivity and get version info."""
    return format_result(ce_client.send_command("ping"))

if __name__ == "__main__":
    mcp.run()
