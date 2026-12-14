// 启动器搜应用用的拼音（需求 05 第 3 条）：名字里的汉字转成全拼和首字母，哔哩哔哩 → bilibili / blbl。
// 用法：pinyin 文件路径 → 文件里一行一个名字，按同样的顺序每行输出「全拼<Tab>首字母」；没有汉字的那行两边都是空的。
// macOS 自带的转换（CFStringTransform 的 Mandarin-Latin，再去声调），本机做，不联网。
// 二进制不进 git：core/pinyin.lua 发现没有或比源码旧，就用 swiftc 现编一个（和 core/ocr.swift 一个做法）。
// 11-07 晚从 plugins/launcher/ 搬到 core：启动器（应用名的拼音）和口令（按读音比：唤醒词、应用名、快捷指令）共用。
import Foundation

// 系统转换读错的常见多音词，整词换掉（只管应用名里会碰到的）
let fixes: [String: String] = ["音乐": "yin yue", "银行": "yin hang", "重庆": "chong qing", "乐器": "yue qi"]

func isHan(_ c: Character) -> Bool {
  c.unicodeScalars.allSatisfy { (0x3400...0x9FFF).contains($0.value) || (0xF900...0xFAFF).contains($0.value) }
}

func latin(_ s: String) -> [String] {
  let m = NSMutableString(string: s)
  CFStringTransform(m, nil, kCFStringTransformMandarinLatin, false)
  CFStringTransform(m, nil, kCFStringTransformStripDiacritics, false)
  return (m as String).lowercased().split(separator: " ").map(String.init)
}

// 一段连着的汉字：先挑出 fixes 里的词，其余整段交给系统转（整段转，多音字按上下文读）
func syllables(_ run: String) -> [String] {
  var out: [String] = [], rest = "", i = run.startIndex
  while i < run.endIndex {
    if let (w, py) = fixes.first(where: { run[i...].hasPrefix($0.key) }) {
      if !rest.isEmpty { out += latin(rest); rest = "" }
      out += py.split(separator: " ").map(String.init)
      i = run.index(i, offsetBy: w.count)
    } else {
      rest.append(run[i]); i = run.index(after: i)
    }
  }
  if !rest.isEmpty { out += latin(rest) }
  return out
}

let path = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ""
guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { exit(2) }
var lines: [String] = []
for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
  var syl: [String] = [], run = ""
  for c in line {
    if isHan(c) { run.append(c) } else if !run.isEmpty { syl += syllables(run); run = "" }
  }
  if !run.isEmpty { syl += syllables(run) }
  let clean = syl.map { $0.filter { $0.isASCII && $0.isLetter } }.filter { !$0.isEmpty }
  lines.append(clean.joined() + "\t" + clean.map { String($0.first!) }.joined())
}
if lines.last == "\t" && text.hasSuffix("\n") { lines.removeLast() }
print(lines.joined(separator: "\n"))
