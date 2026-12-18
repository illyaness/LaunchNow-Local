"""Generate the two LaunchNow PersistentModel conformances for CLT-only builds.

The macOS 15 SDK includes SwiftData but the command line tools omit the @Model
plugin. Keep the original constructors, methods, storage URLs and key attributes.
Fail on unsupported declarations instead of silently changing the schema.
"""

from pathlib import Path
import re
import sys


def expand(match):
    model, fields = match.groups()
    properties = []
    metadata = []
    for line in fields.splitlines():
        declaration = line.partition("//")[0].strip()
        if not declaration:
            continue
        prop = re.fullmatch(r"(@Attribute\(\.unique\) )?var (\w+): (String\??|Int|Date|\[String\])", declaration)
        if not prop:
            raise ValueError(f"Unsupported property in {model}: {declaration}")
        unique, name, field_type = prop.groups()
        key = f"\\{model}.{name}"
        attribute = ", metadata: Schema.Attribute(.unique)" if unique else ""
        metadata.append(f'            .init(name: "{name}", keypath: {key}{attribute}),')
        properties.append(f"""    var {name}: {field_type} {{
        get {{
            registrar.access(self, keyPath: {key})
            return getValue(forKey: {key})
        }}
        set {{
            registrar.withMutation(of: self, keyPath: {key}) {{
                setValue(forKey: {key}, to: newValue)
            }}
        }}
    }}""")

    return f"""final class {model}: PersistentModel {{
    var persistentBackingData: any BackingData<{model}> = {model}.createBackingData()
    private let registrar = ObservationRegistrar()

    init(backingData: any BackingData<{model}>) {{
        persistentBackingData = backingData
    }}

    static var schemaMetadata: [Schema.PropertyMetadata] {{
        [
{chr(10).join(metadata)}
        ]
    }}

{chr(10).join(properties)}

"""


source = Path(sys.argv[1]).read_text(encoding="utf-8")
models, count = re.subn(r"@Model\s+final class (TopItemData|PageEntryData) \{(.*?)(?=    init\()", expand, source, flags=re.S)
if count != 2 or "@Model" in models or "@Attribute" in models:
    raise ValueError("Unexpected LaunchNow model declaration")
print("import Observation")
print(models)
