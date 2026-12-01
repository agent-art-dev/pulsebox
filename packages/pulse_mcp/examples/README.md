# examples/

Output folder of the demo scripts. Everything here except this README is generated and git-ignored.

```bash
npm run demo          # an "agent" composes a 4-bar house groove -> agent_house.wav + agent_session.md
npm run demo:studio   # 3-block song via arrange_song / render_song / render_stems -> studio_demo/
```

Each demo runs the MCP server headless in a fresh temporary workspace, so it never touches your own
`PULSEBOX_STUDIO` directory.
