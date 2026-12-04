// 要点栏取点的回归测试：标哪些点、阶段总结的说明取哪句（压缩前最后一条有内容的消息，没有时从摘要取）。由 tests/run.sh 用 node 运行。
// git 提交和版本号由回响认好放进数据（commit、ver，规则和测试在 Swift 里，见 EchoTranscript.webJSON），这里直接给
const { summaryLine, keyPoints } = require(process.argv[2]);
let failed = 0, count = 0;
const eq = (got, want, what) => { count++; if (got !== want) { failed++; console.log(`  ✗ ${what}：得到 ${JSON.stringify(got)}，应为 ${JSON.stringify(want)}`); } };
// 一次 git 提交：说明第一行、版本号（回响按说明开头的「模块 v版本号」认，见 EchoIndex.versionKey）
const commit = (msg, ver = null) => ({ kind: "tool", name: "Bash", input: {}, result: "", isError: false, commit: msg, ver });

eq(summaryLine("This session is being continued from a previous conversation.\n\n<system-reminder>\n<tools-used-before-summary>Bash</tools-used-before-summary>\n</system-reminder>\nSummary:\n## 1. Primary Request and Intent\n\nThe user is setting up the company NAS."), "The user is setting up the company NAS.", "摘要兜底：跳过开场白、系统标签和标题");
// 要点栏只列三类：手动压缩、每个「模块 + 版本号」的最后一次提交（这一版的终点，说明取第一次那句）、合集里的会话开头
const turns = [
  { role: "user", ts: "2026-11-20T01:00:00Z", text: "把阶段总结做成定位条上的点" },
  { role: "assistant", ts: "2026-11-20T01:01:00Z", blocks: [commit("0.1.0：第一版", "0.1.0"), commit("0.1.0：补文档", "0.1.0"), commit("改注释"), { kind: "text", text: "ok" }] },
  { role: "summary", ts: "2026-11-20T01:30:00Z", trigger: "auto", text: "Summary:\n1. Primary Request and Intent\n自动压缩" },
  { role: "assistant", ts: "2026-11-20T01:40:00Z", blocks: [commit("后台接口 v0.14.2：认人", "后台接口 0.14.2"), commit("会议 v0.14.2：录音", "会议 0.14.2"), commit("后台接口 v0.14.2：补测试", "后台接口 0.14.2")] },
  { role: "user", ts: "2026-11-20T01:50:00Z", text: "做吧" },
  { role: "user", ts: "2026-11-20T01:51:00Z", text: "/compact" },
  { role: "summary", ts: "2026-11-20T02:00:00Z", trigger: "manual", text: "Summary:\n1. Primary Request and Intent\n摘要第一节每次都差不多" },
  { role: "summary", ts: "2026-11-20T03:00:00Z", trigger: "manual", text: "Summary:\n1. Primary Request and Intent\n   The user wants a timeline." },
  { role: "session", ts: "2026-11-21T01:00:00Z", text: "另一个会话" },
];
const keys = keyPoints(turns);
eq(keys.map((k) => `${k.kind}:${k.label}`).join(" | "),
   "commit:0.1.0：第一版 | commit:会议 v0.14.2：录音 | commit:后台接口 v0.14.2：认人 | compact:手动压缩 | compact:手动压缩 | part:另一个会话",
   "只标手动压缩、每个模块加版本号的最后一次提交（说明取第一次那句）、会话开头；自动压缩和不带版本号的提交不标");
eq(keys[3].sub, "把阶段总结做成定位条上的点", "手动压缩的说明取压缩前最后一条有内容的消息，跳过短确认和命令");
eq(keys[4].sub, "The user wants a timeline.", "两次压缩之间没有消息时从摘要里取");
eq(keys.map((k) => k.id).join(","), "k0,k1,k2,k3,k4,k5", "关键点编号连续");
eq(keyPoints([{ role: "assistant", ts: "2026-11-20T01:00:00Z", blocks: [commit("0.8.0：公共层", "0.8.0")] }]).map((k) => k.label).join(" | "),
   "0.8.0：公共层", "只有带 commit 的工具调用算提交（合并提交回响不给 commit）");
// 版本之后没带版本号的提交并进这个版本：位置延到下一个版本之前的最后一次提交，说明取第一次那句
const ext = keyPoints([
  { role: "assistant", ts: "2026-11-20T01:00:00Z", blocks: [commit("方案：论文知识库 v0.1 架构方案", "论文知识库 0.1")] },
  { role: "assistant", ts: "2026-11-20T02:00:00Z", blocks: [commit("方案：按反馈改论文拆解")] },
  { role: "assistant", ts: "2026-11-20T03:00:00Z", blocks: [commit("方案：多用架构图")] },
  { role: "assistant", ts: "2026-11-20T04:00:00Z", blocks: [commit("v0.2：初版跑通", "0.2")] },
]);
eq(ext.map((k) => `${k.turn}:${k.label}`).join(" | "), "2:方案：论文知识库 v0.1 架构方案 | 3:v0.2：初版跑通", "版本之后的无版本提交并进这个版本");
const plain = keyPoints([{ role: "assistant", ts: "2026-11-20T01:00:00Z", blocks: [commit("改 A"), commit("改 B")] }]);
eq(plain.map((k) => k.label).join(" | "), "改 A | 改 B", "会话里一次版本提交都没有时，每次提交都标");

// 回顾：隔 2 小时以上算新的一段，每段留最后一条；手动压缩前 1 小时内有回顾时，压缩那一行用回顾的第一句，这条回顾不再单列
const R = (ts, text) => ({ role: "recap", ts, text });
const rk = keyPoints([
  R("2026-11-20T01:00:00Z", "在做 A。下一步你看一下"),
  R("2026-11-20T01:30:00Z", "A 做完了；下一步发版"),
  R("2026-11-20T05:00:00Z", "在做 B。"),
  { role: "user", ts: "2026-11-20T05:10:00Z", text: "压缩前最后一条有内容的消息" },
  { role: "summary", ts: "2026-11-20T05:20:00Z", trigger: "manual", text: "Summary:\n很长" },
  R("2026-11-20T09:00:00Z", "在做 C"),
]);
eq(rk.map((k) => `${k.kind}:${k.kind === "compact" ? k.sub : k.label}`).join(" | "), "recap:A 做完了 | compact:在做 B | recap:在做 C",
   "回顾每 2 小时一段留最后一条，压缩前 1 小时内的回顾并进压缩那一行");
eq(rk[0].full, "A 做完了；下一步发版", "回顾悬停写全文");
console.log(`  要点 ${count} 项`);
if (failed) { console.log(`失败 ${failed} 项`); process.exit(1); }
