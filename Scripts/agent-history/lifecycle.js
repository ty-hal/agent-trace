// Run in a Codex functions.exec cell from the Agent Trace repository root.
// Select the T3 database that owns this thread.
const database = "~/.t3-secondary/userdata/statev2.sqlite"
const script = "Scripts/agent-history/lifecycle.py"
const baseline = Date.now()
for (const parallel of [false, true]) {
  const samples = {}
  async function run(i) {
    const marker = "ahprobe" + baseline + (parallel ? "p" : "s") + i
    const result = await tools.exec_command({
      cmd: "python3 " + script + " worker " + (i % 2 ? 32 : 1) + " " + marker
    })
    const resumed = Date.now()
    samples[marker] = [...JSON.parse(result.output), resumed]
  }
  for (let i = 0; i < 6; i += 2) {
    if (parallel) await Promise.all([run(i), run(i + 1)])
    else {
      await run(i)
      await run(i + 1)
    }
  }
  // Avoid matching the reporting command itself in either event stream.
  const input = JSON.stringify(samples).replaceAll("ahprobe", "ah\\u0070robe")
  const report = await tools.exec_command({
    cmd: "python3 " + script + " " + database + " <<'EOF'\n" + input + "\nEOF"
  })
  text({parallel, output: report.output})
}
