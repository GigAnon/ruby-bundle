# Prompt to resume this project in a new session

Paste the text below into a new session that has GitHub access to the repo.
Replace `<owner>/<repo>` first. Attach logs/reports if you have some.

---

Resume work on my **ruby-offline** project in GitHub repo `<owner>/<repo>`.
Clone it and read `CLAUDE.md` first: it has the full handover (goal, design,
status, what has and hasn't been tested, lessons learned, how I work). Then
`BUILD.md`.

Short version: it builds a fully offline, path-independent CRuby (AppImage +
extractable AppDir) for an offline Linux x86_64 target (no Docker, no network,
no root, maybe no FUSE). It also has a gem-mirror tool that ships gems, with
native ones precompiled, so gems like asciidoctor can be installed later
without rebuilding. Ruby 3.3.4 (default) and 4.0.7 (latest stable) are both
supported through `RUBY_VERSION`. I build on Debian 13 with Docker, run the
tests on the target, and send you the logs; you iterate.

What to do in this session:
1. Check what this session can reach (ruby-lang.org, rubygems.org, GitHub
   releases, Docker). If it is still git-only, use `tests/dev-native-build.sh`
   as described in CLAUDE.md. If Docker and the real downloads work, run the
   real `./build.sh` first.
2. [Pick one and delete the others]
   a. I ran the build and tests; logs and reports are attached. Make the
      harness reproduce each failure before you fix it.
   b. I haven't run anything yet. Re-verify that the harness still passes for
      both versions, then wait for my logs.
   c. New request: …
3. Work on a branch, run `bash -n`/`sh -n` and the harness (plus a
   target-like run) before you commit, update CLAUDE.md (status and lessons)
   in the same change, and open a PR. Keep messages to me short: what failed,
   the cause, what changed, what to run, and what to send back.

Still open from last time: the appimagetool 1.9.0 and type2-runtime
URLs/SHA256 in `config.env` must be copied from my Frama-C build (I'll
provide them if I haven't yet). I also still have to choose between 3.3.4 and
4.0.7 as the default.
