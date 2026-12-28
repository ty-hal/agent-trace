// Codex functions.exec cell, from the Agent Trace repository root.
const dir = "Scripts/agent-history/"
const db = "~/.t3-secondary/userdata/statev2.sqlite"
const samples = {}
const batch = Date.now()
for (let i = 0; i < 3; i++) {
  await Promise.all(["natural", "late", "terminate", "grace"].map(async mode => {
    const marker = "cleanprobe" + batch + mode + i
    const worker = mode === "late" ? "natural" : mode
    const start = Date.now()
    const first = await tools.exec_command({
      cmd: "python3 " + dir + "cleanup_probe.py " + worker + " " + marker,
      yield_time_ms: 250
    })
    const yielded = Date.now()
    if (!first.session_id) throw Error("Expected a yielded command")
    if (mode === "late") await new Promise(resolve => setTimeout(resolve, 1400))
    const last = await tools.write_stdin({session_id: first.session_id, chars: "", yield_time_ms: 5000})
    const resumed = Date.now()
    const [exit, rss, cleanup] = JSON.parse(first.output + last.output)
    samples[marker] = [exit, rss, resumed]
    text({mode, yield_ms: yielded-start, exit_ms: exit-start, cleanup_ms: cleanup})
  }))
}
const input = JSON.stringify(samples).replaceAll("cleanprobe", "clean\\u0070robe")
const report = await tools.exec_command({
  cmd: "python3 " + dir + "lifecycle.py " + db + " <<'EOF'\n" + input + "\nEOF"
})
if (report.exit_code !== 0) throw Error(report.output)
const lines = report.output.trim().split("\n")
Object.keys(samples).forEach((marker, i) => {
  const trial = marker.slice(("cleanprobe" + batch).length)
  text({trial, ...JSON.parse(lines[i])})
})
