#!/usr/bin/env python3
"""The Odin bindings match the C headers to the byte. Usage: test.py. Needs vendor/sc2,
libsc2fields, vendor/forms' libforms, libicons and libshapes built. Both printers are generated from the headers, so a field or constant the
header gains and the binding lacks fails to compile."""
import os, re, subprocess, sys, tempfile

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
sys.path.insert(0, os.path.join(ROOT, "tests"))
import headless
from headless import check

# header -> the Odin package that binds it, and the prefix its names drop
BINDINGS = {
    "vendor/sc2/include/sc2.h": ("sc2", "figlibs:libsc2ui/src/sc2", "sc2_"),
    "figlibs/libsc2fields/src/sc2_fields.h": ("sc2_fields", "figlibs:libsc2fields/src", "sc2_"),
    "vendor/forms/libforms/src/forms.h": ("forms", "forms:libforms/src", "forms_"),
    "figlibs/libicons/src/icons.h": ("icons", "figlibs:libicons/src", "icons_"),
    "figlibs/libshapes/src/shapes.h": ("shapes", "figlibs:libshapes/src", "shapes_"),
}
OPAQUE = {"sc2_fields"}  # kept opaque in Odin, so only its constants are mirrored


def odin_type(name, prefix):
    return name.removeprefix(prefix).title().replace("_", "")


def parse(path):
    """(constants, {struct: [fields]}) from one header."""
    text = re.sub(r"//[^\n]*", "", open(path).read())
    constants = [item.split("=")[0].strip() for body in re.findall(r"enum\s*{([^}]*)}", text)
                 for item in body.split(",") if item.strip()]
    bodies = re.findall(r"typedef struct\s*{([^}]*)}\s*(\w+);", text)
    bodies += [(body, name) for name, body in re.findall(r"struct\s+(\w+)\s*{([^}]*)};", text)]
    structs = {}
    for body, name in bodies:  # each declarator's last word, past its type, stars and [size]
        structs[name] = [re.search(r"(\w+)\s*(\[[^\]]*\])?\s*$", declarator).group(1)
                         for statement in body.split(";") if statement.strip()
                         for declarator in statement.split(",")]
    return constants, structs


c_lines, odin_lines, imports = [], [], []
for header, (package, path, prefix) in BINDINGS.items():
    constants, structs = parse(os.path.join(ROOT, header))
    imports.append(f'import {package} "{path}"')
    for constant in constants:
        c_lines.append(f'printf("{constant} %lld\\n", (long long){constant});')
        odin_lines.append(f'fmt.println("{constant}", {package}.{constant.removeprefix(prefix.upper())})')
    for struct, fields in structs.items():
        if struct in OPAQUE:
            continue
        odin_struct = f"{package}.{odin_type(struct, prefix)}"
        c_lines.append(f'printf("{struct} %zu\\n", sizeof({struct}));')
        odin_lines.append(f'fmt.println("{struct}", size_of({odin_struct}))')
        for field in fields:
            c_lines.append(f'printf("{struct}.{field} %zu\\n", offsetof({struct}, {field}));')
            odin_lines.append(f'fmt.println("{struct}.{field}", offset_of({odin_struct}, {field}))')

build = tempfile.mkdtemp()
c_source = os.path.join(build, "layout.c")
with open(c_source, "w") as file:
    file.write("#include <stddef.h>\n#include <stdio.h>\n")
    file.writelines(f'#include "{os.path.join(ROOT, header)}"\n' for header in BINDINGS)
    file.write("int main(void) {\n" + "\n".join(c_lines) + "\nreturn 0;\n}\n")
odin_directory = os.path.join(build, "layout")
os.mkdir(odin_directory)
with open(os.path.join(odin_directory, "layout.odin"), "w") as file:
    file.write("package layout\nimport \"core:fmt\"\n" + "\n".join(imports))
    file.write("\nmain :: proc() {\n" + "\n".join(odin_lines) + "\n}\n")

subprocess.run(["cc", "-std=c99", c_source, "-o", os.path.join(build, "c_layout")], check=True)
odin = subprocess.run(["odin", "build", odin_directory, "-collection:figlibs=" + os.path.join(ROOT, "figlibs"),
                       "-collection:forms=" + os.path.join(ROOT, "vendor", "forms"),
                       "-out:" + os.path.join(build, "odin_layout")], capture_output=True, text=True)
check(odin.returncode == 0, "the bindings name every constant, struct and field the headers have")
if odin.returncode:
    print(odin.stderr)
else:
    c_output = subprocess.run([os.path.join(build, "c_layout")], capture_output=True, text=True).stdout.splitlines()
    odin_output = subprocess.run([os.path.join(build, "odin_layout")], capture_output=True, text=True).stdout.splitlines()
    differences = [f"  C {c}  Odin {o}" for c, o in zip(c_output, odin_output) if c != o]
    if differences:
        print("\n".join(differences))
    check(len(c_output) == len(odin_output) and not differences,
          f"every size, offset and constant matches ({len(c_output)} compared)")

sys.exit(headless.failures != 0)
