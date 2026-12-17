#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
{
  sed -n '/^    func restore()/p; /^    func change(/,/^}/p' Source/Switches.swift | sed '/^}/d; s/"idleTime" as CFString/"idleTime"/;s/DispatchQueue.main.asyncAfter(deadline:.now()+0.85){self.check(i,on)}/self.check(i,on)/'
  sed -n '/^    func requestQuit(/,/^    }/p' Source/Pins.swift | sed '/NSApp.activate/d;s/NSAlert()/Alert()/;s/NSSound.beep();//'
  sed -n '/^    func media(/,/^    }/p' Source/Tools.swift | sed 's/guard AXIsProcessTrusted().*/guard trusted else {return}/;s/e?.cgEvent?.post(tap:.cghidEventTap)/events.append(e!.data1)/'
  sed -n '/^    func zone(/,/^    }/p; /^    @MainActor func shift(/,/^    }/p' Source/Layout.swift | sed -E '/CGWarpMouseCursorPosition|let startCursor|let visible =|Task.sleep/d;s/AXIsProcessTrusted\(\)/trusted/;s/NSEvent.pressedMouseButtons == 0/trusted/;s/NSScreen.screens/[CGRect(x:0,y:0,width:1440,height:900)]/g;s/\$0.frame\./$0./g;s/CGEventSource\(stateID:.hidSystemState\)/0/;s/let ev = CGEvent/var ev = MockEvent/;s/:CGEvent\)/:MockEvent)/;s/->CGEvent\?/->MockEvent?/;s/if attempt == 0 .*postToPid.*/record(e)/'
  sed -n '/^    func login(/,/^    }/p' Source/main.swift
} > "$tmp/handlers"
if grep -Eq 'postToPid|\.post\(|CGWarpMouseCursorPosition|NSApp\.' "$tmp/handlers"; then exit 1; fi
sed -n '/^    var quitTarget:/,/^    }/p' Source/Pins.swift | sed 's/NSRunningApplication/App/g' > "$tmp/target"
sed "/\/\/ QUIT_TARGET/r $tmp/target
/\/\/ HANDLERS/r $tmp/handlers" Tests/Isolated.swift > "$tmp/Tests.swift"
args=()
if [[ -f Source/fix.yaml ]]; then
  args=(-vfsoverlay "$PWD/Source/fix.yaml" -Xcc -ivfsoverlay -Xcc "$PWD/Source/fix.yaml")
fi
swiftc "${args[@]}" -module-cache-path "${TMPDIR:-/tmp}/shitie-cache" -swift-version 5 -parse-as-library "$tmp/Tests.swift" -o "$tmp/check"
"$tmp/check"
