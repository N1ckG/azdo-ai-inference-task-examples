"""Modifies DataService.cs to return null instead of a valid list, simulating a bug."""
import re

path = "src/DotnetApp/Services/DataService.cs"

with open(path) as f:
    content = f.read()

# Replace the multi-line return statement with return null
patched = re.sub(
    r'return new List<DataItem>.*?;',
    'return null!;',
    content,
    flags=re.DOTALL
)

if patched == content:
    print(f"WARNING: Pattern not found in {path}, file may already be patched")
else:
    with open(path, 'w') as f:
        f.write(patched)
    print(f"Bug injected: {path} now returns null")
    print("DataController.GetItems() will throw NullReferenceException on items.Count")
