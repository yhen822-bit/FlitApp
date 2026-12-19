#!/bin/bash
# Compare the shipping matcher against the first pre-learning revision.
# Compile only its value types to keep UI, indexing and database work out of the sample.
set -euo pipefail
cd "$(dirname "$0")/.."
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
for rev in 113025c current; do
  sourcefile() {
    if [[ "$rev" == current ]]; then cat "Sources/Flit/$1.swift"
    else git show "$rev:Sources/Flit/$1.swift"; fi
  }
  {
    echo 'import Foundation'
    echo 'enum Strings { static let apps="应用", links="快捷链接", commands="命令", chromeBookmarks="Chrome 书签" }'
    sourcefile Features/Launcher/Results | sed -n '/^struct ResultRow:/,/^  var copiedAt/p'
    echo '}'
    sourcefile Features/Apps/AppIndex | sed -n '/^struct IndexedApp:/,/^}/p'
    if [[ "$rev" == current ]]; then sourcefile Features/Apps/Learning | sed '/^extension Storage/,$d'; fi
    sourcefile Features/Apps/Ranking
    sourcefile Core/Fuzzy
    cat <<'SWIFT'
var rank = Ranking()
let now = Date()
let apps = (0..<10000).map { i in
  let word = i % 10 == 0 ? "alpha" : "beta"
  return ResultRow(id:"app:\(i)",title:"\(word) \(i)",subtitle:"",symbol:"",group:Strings.apps,terms:["\(word) \(i)"],sortIndex:i)
}
let commands = apps.enumerated().map { i, row in
  ResultRow(id:"window.\(i)",title:row.title,subtitle:"",symbol:"",group:Strings.commands,terms:row.terms,sortIndex:i)
}
func measure(_ q:String, _ list:[ResultRow]) {
  var times = [Double]()
  var index = 0
  for i in 0..<43 {
    let start = ProcessInfo.processInfo.systemUptime
    let rows = Fuzzy.search(list,query:q,ranking:rank,now:now)
    let ms = (ProcessInfo.processInfo.systemUptime-start)*1000
    if i>=3 { times.append(ms) }
    index = rows.firstIndex { $0.id == list[90].id }!
  }
  times.sort()
  print(list[90].id,q,"median",times[19],"p95",times[37],"rank",index+1,"keys",index+q.count+1)
}
measure("al",apps)
for _ in 0..<3 {rank.record("90",query:"al",now:now)}
measure("al",apps)
rank = Ranking()
measure("al",commands)
SWIFT
    if [[ "$rev" == current ]]; then echo 'for _ in 0..<3 {rank.smart.record("window.90",query:"al",now:now)}'; fi
    echo 'measure("al",commands)'
  } > "$dir/$rev.swift"
  swiftc -O "$dir/$rev.swift" -o "$dir/$rev"
done
for i in 1 2 3; do for rev in 113025c current; do echo "$rev"; "$dir/$rev"; done; done
