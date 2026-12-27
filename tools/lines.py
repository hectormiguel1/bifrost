"""Runs inside GDB. Count a line only when its machine code actually executes."""
import gdb
import os
from pathlib import Path
import re

gdb.execute("set pagination off")
gdb.execute("set confirm off")
gdb.execute("set print thread-events off")
gdb.execute("set breakpoint always-inserted on")
gdb.execute("starti", to_string=True)  # relocate PIE before reading line tables
root = Path.cwd()
project = Path(os.environ["BIFROST_ROOT"])
lines = {name: set() for name in Path("sources").read_text().splitlines()}
hits = {name: set() for name in lines}
sites = {}
gdb.execute("maintenance expand-symtabs " + re.escape(str(root)))
tables = gdb.execute("maintenance info line-table " + re.escape(str(root)), to_string=True)
name = None
for row in tables.splitlines():
    if row.startswith("symtab: "):
        name = row[8:].split(" ((struct")[0].removeprefix(str(root) + "/")
    elif name in lines:
        fields = row.split()
        if len(fields) >= 5 and fields[1].isdigit() and fields[4] == "Y":
            line = int(fields[1])
            if line > 0:
                lines[name].add(line)
                sites.setdefault(fields[2], []).append((name, line))
for name, executable in lines.items():
    if not executable:
        raise gdb.GdbError("No DWARF statements for " + name)


class Probe(gdb.Breakpoint):
    def __init__(self, pc, locations):
        super().__init__("*" + pc, internal=True)
        self.rows = locations

    def stop(self):
        for filename, line in self.rows:
            hits[filename].add(line)
        self.enabled = False
        return False


for pc, locations in sites.items():
    Probe(pc, locations)
gdb.execute("continue")
if gdb.convenience_variable("_exitcode") is None or int(gdb.convenience_variable("_exitcode")):
    gdb.execute("thread apply all bt 15", to_string=False)
    raise gdb.GdbError("Test executable did not exit successfully")
total = covered = 0
with (project / "build" / os.environ["BIFROST_REPORT"]).open("w") as out:
    for name, executable in lines.items():
        count = len(hits[name])
        total += len(executable)
        covered += count
        missed = ", ".join(map(str, sorted(executable - hits[name])))
        print(f"{name:32} {count:4}/{len(executable):4} {100*count/len(executable):5.1f}%  {missed}")
        print("SF:" + str(project / name), file=out)
        for line in sorted(executable):
            print(f"DA:{line},{int(line in hits[name])}", file=out)
        print("end_of_record", file=out)
print(f"Total {covered}/{total} executable lines, {100*covered/total:.2f}%")
if 100 * covered < 80 * total:
    raise gdb.GdbError("Line coverage below 80%")
