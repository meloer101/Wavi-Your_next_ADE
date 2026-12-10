// Inputs and outputs of check-commands.ts for the native app's Swift port to replay (PRD §6.21: the TS implementation
// is the behaviour reference until N5). This test recomputes them with the TS functions, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/check-commands.vectors.test.ts` writes it after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviKitTests/CheckCommandsTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { checkRunsOf, kindOfName, outputVerdict, splitShell, type BashResult } from './check-commands'
import { packRuns, swiftStrings, withoutRepeatedCases } from './swift-vectors'
import type { CheckKind } from './turn-checks'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/check-commands.json')

const SPLIT: string[] = [
  `cd "/a b" && npm test 2>&1 | tail -n 20; echo 'x && y'`,
  '# run it\nnpm run lint\n\nnpm test\n',
  'a;;b',
  'a ;',
  'a &',
  'a & b',
  'a &&',
  'a || b | c |& d',
  'a\\\nb c\\ d',
  'echo "a \\"b\\" \\$c" \'d\\e\'',
  'echo "unclosed',
  "echo 'unclosed",
  'trailing\\',
  'x #not a comment',
  'x # a comment ; npm test\nnpm run lint',
  'a&>file b >&2 c<&3 &>>f',
  '(cd app && npm test) ; { npm run lint; }',
  'f(x) g{y}',
  'a\tb\t\tc',
  '\n\n;\n',
  '',
  '   ',
  'a ; ; & b',
  '测试 😀 "引号 内"',
  'a b',
  'npm test ;\n',
  'x &; y'
]

const NAMES: string[] = [
  'test:e2e', 'lint:css', 'typecheck', 'type-check', 'check:types', 'build:web', 'format:check', 'dev', 'start', 'check',
  'test', 'tests', 'Test:Unit', 'TYPECHECK', 'typeCheck', 'type_check', 'types', 'tsc', 'check-types', 'typing', 'mypy',
  'pyright', 'ci:typecheck', 'pre-typecheck', 'lint', 'lints', 'linter', 'eslint', 'stylelint', 'biome', 'clippy', 'ruff',
  'flake8', 'pylint', 'fmt:check', 'check:format', 'check:lint', 'prettier:check', 'fmt-check', 'format-check', 'format',
  'spec', 'specs', 'e2e', 'unit', 'integration', 'vitest', 'jest', 'playwright', 'cypress', 'pytest', 'coverage',
  'testing', 'contest', 'build', 'compile', 'bundle', 'dist', 'build-all', 'prebuild', 'rebuild', 'dist:mac', 'distribute',
  'unit_tests', 'web:test', 'a:b:test', 'my-lint-rules', 'xtypes', 'types:x', '', 'ＴＥＳＴ', 'TİST', 'LİNT',
  'checK:types', 'testK', 'ſpec', '测试', 'lint😀', 'LINT'
]

const kinds: CheckKind[] = ['test', 'lint', 'typecheck', 'build']

const LONG = 'x'.repeat(16_000)
const VERDICT: Array<[CheckKind | 'all', string]> = [
  // check-commands.test.ts
  ['test', ' Test Files  1 failed | 2 passed (3)\n      Tests  1 failed | 11 passed (12)'],
  ['test', ' Test Files  3 passed (3)\n      Tests  12 passed (12)'],
  ['test', 'Tests:       2 failed, 30 passed, 32 total'],
  ['test', 'Tests:       32 passed, 32 total'],
  ['test', '========= 1 failed, 3 passed in 0.12s ========='],
  ['test', '========= 4 passed in 0.12s ========='],
  ['test', '--- FAIL: TestLogin (0.00s)\nFAIL\nFAIL\texample.com/api\t0.01s'],
  ['test', 'ok  \texample.com/api\t0.011s'],
  ['test', 'test result: FAILED. 3 passed; 1 failed'],
  ['test', 'test result: ok. 4 passed; 0 failed'],
  ['test', '  2 failed\n    [chromium] › a.spec.ts:3:1 › login\n  10 passed (12.3s)'],
  ['test', '  12 passed (8.1s)'],
  ['typecheck', "src/a.ts(3,7): error TS2322: Type 'string' is not assignable to type 'number'."],
  ['typecheck', 'Found 2 errors in 1 file (checked 10 source files)'],
  ['typecheck', 'Success: no issues found in 10 source files'],
  ['typecheck', '0 errors, 0 warnings, 0 informations'],
  ['lint', '✖ 3 problems (2 errors, 1 warning)'],
  ['lint', 'All checks passed!'],
  ['lint', 'Found 4 errors.\n[*] 3 fixable with the `--fix` option.'],
  ['lint', '[warn] Code style issues found in 2 files. Run Prettier with --write to fix.'],
  ['build', '✓ built in 1.32s'],
  ['build', 'error during build:\nRollupError: Could not resolve "./x"'],
  ['test', 'some unrelated output'],
  ['lint', '\u001b[32m✓\u001b[0m All checks passed!'],
  ['test', `      Tests  1 failed | 11 passed (12)\n${' ✓ src/a.test.ts (3 tests) 4ms\n'.repeat(80)}      Tests  12 passed (12)\n`],
  // One case per pattern (test).
  ['test', 'Test failed'],
  ['test', '  Tests 3 failed'],
  ['test', 'Tests  2 failed (5)'],
  ['test', 'Test Files 1 failed'],
  ['test', 'Tests failed\b'],
  ['test', '\n\n   Tests\n  4 failed'],
  ['test', 'Tests: 0 failed, 3 passed'],
  ['test', '=== 2 errors in 1.0s'],
  ['test', '== x 1 error in 3s'],
  ['test', '= 3 failed in 1.2.3s'],
  ['test', 'FAIL'],
  ['test', 'FAILURE'],
  ['test', 'xFAIL'],
  ['test', ' 3 failed'],
  ['test', '30 failed but\n0 failed'],
  ['test', 'FAILED (failures=1)'],
  ['test', '  2 failing'],
  ['test', '3 examples, 1 failure'],
  ['test', 'run: 10 examples, 2 failures'],
  ['test', '10 examples, 0 failures'],
  ['test', 'Command failed with exit code 1.'],
  ['test', 'Command failed with exit code 0.'],
  ['test', 'npm ERR! code ELIFECYCLE'],
  ['test', 'npm ERR! Test failed.  See above for more details.'],
  ['test', ' ELIFECYCLE  Command failed.'],
  ['test', 'Tests 12 passed failed'],
  ['test', 'Tests 12 passed (12) and nothing failed'],
  ['test', 'Tests 12 passed failed'],
  ['test', 'Tests: 5 passed, 0 failed'],
  ['test', 'Tests: 5 passed, 5 total'],
  ['test', '=== 5 passed, 1 warning in 2.00s ==='],
  ['test', '=== 5 passed, 1 error in 2.00s ==='],
  ['test', 'ok\tpkg\t1.5s'],
  ['test', 'ok pkg s'],
  ['test', 'test result: ok.'],
  ['test', 'test result: okay'],
  ['test', '   7 passed (1s)'],
  ['test', 'OK'],
  ['test', 'OK (skipped=1)'],
  ['test', 'OKAY'],
  ['test', '  3 passing (20ms)'],
  ['test', '  3 passing (20ms)\n  1 failing'],
  ['test', '  3 passing\n\n\n  1 pending'],
  ['test', 'FAIL a.test.ts\n' + 'z'.repeat(1990) + '\nTests 3 passed'],
  ['test', 'FAIL a.test.ts\n' + 'z'.repeat(2100) + '\nTests 3 passed'],
  ['test', 'Tests 3 passed\nFAIL later'],
  ['test', '\r\nFAIL\r\n'],
  ['test', 'line FAIL'],
  ['test', 'line\u0085FAIL'],
  ['test', ' 　Tests 2 passed'],
  ['test', '\u0085Tests 2 passed'],
  ['test', '١ failed'],
  ['test', '\u001b[31mFAIL\u001b[0m'],
  ['test', '\u001b[?25lTests 4 passed'],
  ['test', 'FAIL\u001b'],
  // typecheck
  ['typecheck', 'error TS2: x'],
  ['typecheck', 'Found 1 error'],
  ['typecheck', 'Found 1 errors in 2 files'],
  ['typecheck', 'Found 0 errors. Watching for file changes.'],
  ['typecheck', '2 errors, 1 warning'],
  ['typecheck', 'svelte-check found 3 errors and 0 warnings'],
  ['typecheck', 'svelte-check found 0 errors and 0 warnings'],
  ['typecheck', 'error[E0308]: mismatched types'],
  ['typecheck', 'error: could not compile'],
  ['typecheck', '    Finished `dev` profile [unoptimized + debuginfo] target(s) in 0.31s'],
  ['typecheck', 'error TS1: x\n' + 'y'.repeat(2500) + '\nSuccess: no issues found'],
  // lint
  ['lint', '✖ 1 problem (1 error, 0 warnings)'],
  ['lint', '✖ 2 problems (0 errors, 2 warnings)'],
  ['lint', 'error[E501]: line too long'],
  ['lint', 'error: unused variable'],
  ['lint', 'warning[x]: y'],
  ['lint', '3 issues:\n* a'],
  ['lint', '0 issues.'],
  ['lint', '  0 issues'],
  ['lint', '0 issues found'],
  ['lint', 'would reformat a.py'],
  ['lint', 'Would reformat: b.py'],
  ['lint', 'src/a.py:3:1: E302 expected 2 blank lines'],
  ['lint', 'src/a.py:3:1: e302 lower'],
  ['lint', 'All matched files use Prettier code style!'],
  ['lint', 'Checked 12 files in 3ms. No fixes applied.'],
  ['lint', 'Checked 1 file in 3ms. No fixes applied.'],
  ['lint', '    Finished dev target(s) in 2s'],
  // build
  ['build', 'ERROR DURING BUILD'],
  ['build', 'Failed to compile.'],
  ['build', 'webpack compiled with 2 errors'],
  ['build', 'webpack compiled successfully'],
  ['build', 'Compiled successfully in 3s'],
  ['build', 'build FAILED'],
  ['build', '** BUILD FAILED **'],
  ['build', '** BUILD SUCCEEDED **'],
  ['build', 'BUILD SUCCEEDED'],
  ['build', 'Build Succeeded'],
  ['build', 'error TS2307: Cannot find module'],
  ['build', 'Build ſucceeded'],
  ['build', 'build Kailed'],
  // Long outputs: only the last 16 000 units are read.
  ['test', `FAIL\n${LONG}`],
  ['test', `${LONG}\nFAIL`],
  ['test', `FAIL\n${'y'.repeat(15_994)}`],
  ['test', `FAIL\n${'y'.repeat(15_995)}`],
  ['test', `Tests 3 passed${'\n'.repeat(15_990)}`],
  ['test', `😀${'q'.repeat(15_999)}`],
  ['all', ''],
  ['all', '\n'],
  ['all', 'Tests 3 passed\nAll checks passed!\nFound 0 errors\n✓ built in 1s\n']
]

/** The kind lists the vectors were written with: `all` is every kind. */
const verdictCases = VERDICT.flatMap(([kind, output]) => (kind === 'all' ? kinds : [kind]).map((k) => ({ kind: k, output })))

type Scripts = Record<string, Record<string, string>>

interface RunCase {
  command: string
  result: BashResult
  dir?: string
  scripts?: Scripts
}

const ok: BashResult = { exitCode: 0, output: '' }
const failed: BashResult = { exitCode: 1, output: '' }

const KINDS_OF: string[] = [
  // check-commands.test.ts
  'npm test', 'npm t', 'npm run test:unit -- --run', 'pnpm lint', 'pnpm -C packages/web run typecheck', 'yarn build',
  'yarn workspace web test', 'bun test', 'bun run lint', 'npx vitest run src/a.test.ts', './node_modules/.bin/vitest',
  'npx tsc --noEmit -p tsconfig.web.json', 'npx eslint .', 'npx prettier --check .', 'npx prettier --write .',
  'CI=1 npx jest --ci', 'pytest -q tests/test_api.py', 'python -m pytest', 'uv run pytest -x', 'poetry run mypy src',
  'ruff check .', 'ruff format --check', 'ruff format', 'go test ./...', 'go vet ./...', 'go build ./cmd/server',
  'cargo test --workspace', 'cargo clippy -- -D warnings', 'cargo check', 'cargo fmt --check', 'swift test',
  'xcodebuild -scheme App test', 'make test', 'make lint typecheck', 'make', 'turbo run lint test',
  'npx nx run-many -t build,test', 'npx playwright test e2e/a.spec.ts', 'npx playwright install', 'timeout 120 npm test',
  'env NODE_ENV=test npm test', 'time npx vite build', "bash -lc 'npm run lint && npm test'",
  'npm run lint && npm run typecheck && npm test', 'npm install', 'npm run dev', 'git commit -m "fix tests"',
  'grep -rn test src', 'cat package.json | grep test', 'tsc --version', 'rg vitest',
  // Every wrapper.
  'command npm test', 'exec vitest', 'nice -n 10 jest', 'nohup pytest', 'caffeinate -i npm test', 'xvfb-run -a npx playwright test',
  'stdbuf -oL pytest', 'unbuffer npm test', 'dotenv -e .env -- jest', 'pnpx vitest', 'bunx eslint .', 'with-env tsc',
  'env -i A=1 B=2 pytest', 'env', 'timeout -s KILL 60 pytest', 'gtimeout 5m cargo test', 'timeout', 'dotenvx run -f .env -- npm test',
  'dotenvx run npm test', 'pnpm exec vitest', 'pnpm dlx eslint .', 'yarn exec jest', 'yarn dlx tsc', 'bun x vitest', 'bun exec tsc',
  'npm exec -- vitest run', 'npm exec --yes vitest', 'npm x tsc', 'pipenv run pytest', 'hatch run pytest', 'pdm run mypy .',
  'rye run ruff check', 'bundle exec rspec', 'bundle exec rubocop', 'python3 -m mypy .', 'python3.12 -m pytest', 'python3.1x -m pytest',
  'python -m unittest', 'python -c "print(1)"', '/usr/bin/time -v pytest', 'npx npx npx npx npx npx npx npx npx vitest',
  'time time time time time time time time pytest', 'A=1 B=2 npm test', 'A=1 echo B=2 npm test',
  // Package managers.
  'npm tst', 'npm run-script lint', 'npm rum lint', 'npm urn lint', 'npm run', 'npm run --silent', 'npm --prefix web test',
  'npm --prefix=web run lint', 'pnpm --filter web test', 'pnpm -F web lint', 'pnpm -w build', 'pnpm --dir ./web typecheck',
  'pnpm --cwd=../x lint', 'yarn workspace web', 'yarn workspace', 'yarn add vitest', 'yarn', 'pnpm install', 'pnpm start',
  'bun lint', 'bun build ./src --outdir dist', 'bun test a.test.ts', 'npm lint', 'npm run e2e:ui', 'npm run format',
  'pnpm run -r test', 'npm test -- --watch', 'npm run test -- -t login', 'npm run lint -- .', 'npm --version',
  // Tools.
  'vitest', 'vitest run', 'vitest watch', 'vitest bench', 'vitest list', 'vitest typecheck', 'vitest run --reporter dot',
  'vitest run --reporter=dot a', 'vitest --project unit', 'vitest -t x', 'vitest --testNamePattern=x', 'vitest -- a', 'vitest . ./',
  'jest --findRelatedTests a.ts', 'jest --onlyChanged', 'mocha', 'pytest -k login', 'pytest --lf', 'pytest --tb short',
  'pytest -x', 'pytest -p no:cacheprovider', 'eslint --max-warnings 0 src', 'eslint --ext .ts .', 'eslint -c x.json',
  'tsc -b', 'tsc -p .', 'vue-tsc --noEmit', 'svelte-check', 'mypy', 'pyright', 'ty check', 'webpack', 'rollup -c',
  'tsup', 'ninja -C out', 'esbuild a.ts', 'esbuild a.ts --bundle', 'cmake -B b', 'cmake --build b', 'zig build',
  'zig build test', 'zig test a.zig', 'bazel build //...', 'bazel test //...', 'bazelisk build x', 'flow', 'flow check',
  'flow status', 'black --check .', 'black .', 'isort --check-only .', 'gofmt -l .', 'gofmt -w .', 'swiftformat --lint .',
  'swiftformat .', 'deno fmt --check', 'deno fmt', 'deno lint', 'deno test', 'deno check main.ts', 'mix format --check-formatted',
  'mix test', 'mix credo', 'mix dialyzer', 'mix compile', 'prettier -l .', 'prettier --list-different .', 'prettier -c src/a.ts',
  'xcodebuild -list', 'xcodebuild -showsdks', 'xcodebuild -version', 'xcodebuild analyze', 'xcodebuild', 'xcodebuild -scheme A build',
  'xcodebuild test-without-building', 'cargo nextest run', 'cargo b', 'cargo t', 'cargo c', 'cargo build --release',
  'cargo fmt', 'cargo run', 'go run .', 'swift build', 'dotnet test', 'dotnet build', 'rake spec', 'mvn verify', 'mvn package',
  './mvnw install', './gradlew test', './gradlew assemble', './gradlew lint', './gradlew :app:testDebug', './gradlew clean',
  'gradle check', 'biome ci .', 'biome check .', 'biome lint', 'playwright test', 'cypress run', 'vite build', 'vite',
  'next build', 'next lint', 'nuxt typecheck', 'nuxi build', 'astro check', 'astro build', 'electron-vite build', 'parcel build a.html',
  'flutter analyze', 'flutter test', 'flutter build ios', 'dart analyze', 'dart test', 'srb tc', 'steep check', 'tox', 'tox -e py311',
  'nox', 'rspec spec/a_spec.rb', 'rubocop', 'golangci-lint run', 'shellcheck a.sh', 'tsd', 'clippy', 'ktlint', 'xo', 'standard',
  'tap', 'ava', 'ctest', 'tsc -h', 'eslint --init', 'jest --watch', 'vitest init', 'pytest help',
  // make / just / task / mise / turbo / nx / lerna / moon.
  'make check', 'make all', 'make -j4', 'make -C sub test', 'gmake', 'gmake build', 'just', 'just lint', 'task test:unit',
  'mise run lint', 'mise r test', 'mise test', 'mise', 'make VERBOSE=1 test', 'make web:test', 'make test:web', 'make ci:lint',
  'make type:x', 'make a:b:typecheck', 'turbo build', 'turbo run build --filter web', 'nx run-many --target=build', 'nx run-many --target build',
  'nx run-many --targets build,lint', 'nx run-many -t', 'nx affected -t test', 'lerna run test', 'moon run :lint', 'turbo lint lint test',
  // sh -c, pipes, operators, cd, redirections.
  "sh -c 'npm test'", "zsh -ic 'pytest'", "bash -ec 'set -e; tsc'", "bash -c ''", 'bash -x a.sh', "sh -c \"sh -c 'sh -c \\\"sh -c pytest\\\"'\"",
  "sh -c \"sh -c 'sh -c pytest'\"", "sh -c 'sh -c pytest'", 'npm test > out.log 2>&1', 'npm test 2> err', 'npm test >out', 'npm test &>log',
  '> out npm test', '< in pytest', 'pytest 2>&1 >&2', 'echo "npm test"', "echo 'tsc' | sh", '(npm test)', '{ npm run lint; }',
  'npm test && npm test', 'npm run lint;npm run lint', 'cd /x && cd y && cd ../z && npm test'
]

const RUNS: RunCase[] = [
  ...KINDS_OF.map((command) => ({ command, result: ok })),
  // check-commands.test.ts
  { command: 'npm test', result: ok, dir: '/repo' },
  { command: 'cd web && npm test', result: failed, dir: '/repo' },
  { command: 'npm run lint && npm test', result: ok, dir: '/repo' },
  { command: 'npm run lint && npm test', result: failed, dir: '/repo' },
  {
    command: 'npm test && npm run lint',
    result: { exitCode: 1, output: ' Test Files  3 passed (3)\n      Tests  12 passed (12)\n\n✖ 2 problems (2 errors, 0 warnings)\n' },
    dir: '/repo'
  },
  { command: 'npm test 2>&1 | tail -n 20', result: { exitCode: 0, output: ' Test Files  1 failed | 2 passed (3)\n      Tests  1 failed | 11 passed (12)\n' } },
  { command: 'npm test 2>&1 | tail -n 20', result: ok },
  { command: 'set -o pipefail; npm test | tail', result: failed },
  { command: 'npm test; echo done', result: { exitCode: 0, output: '      Tests  12 passed (12)\ndone\n' } },
  { command: 'npm test || true', result: ok },
  { command: 'npm test &', result: ok },
  { command: 'pytest', result: { exitCode: null, output: '===== 2 failed, 10 passed in 0.52s =====\n' } },
  { command: 'pytest', result: { exitCode: null, output: '===== 12 passed in 0.52s =====\n' } },
  { command: './scripts/check.sh && npx tsc --noEmit', result: { exitCode: null, output: '' } },
  { command: 'npm test', result: { exitCode: 0, output: '', interrupted: true } },
  { command: 'npm test', result: { exitCode: 1, output: 'Tests 3 passed', interrupted: false } },
  { command: 'npx vitest run src/a.test.ts', result: ok },
  { command: 'npx vitest run -t "login"', result: ok },
  { command: 'npm test -- src/a', result: ok },
  { command: 'npx eslint src/a.ts', result: ok },
  { command: 'CI=1 npm test 2>&1', result: ok },
  { command: `npx vitest run ${'x/'.repeat(100)}a.test.ts`, result: ok },
  // Commands past 120 units, with a cut inside a surrogate pair, quoting.
  { command: `npx vitest run ${'😀'.repeat(60)}`, result: ok },
  { command: `npx vitest run a${'😀'.repeat(60)}`, result: ok },
  { command: `npx vitest run ${'b'.repeat(105)}`, result: ok },
  { command: `npx vitest run ${'b'.repeat(106)}`, result: ok },
  { command: `npx vitest run ${'测'.repeat(200)}`, result: ok },
  { command: `npx vitest run "a b" 'c"d' "e'f" '$x' 'a\\b' '\`x\`' "tab\there"`, result: ok },
  { command: 'env -u X A=1 npm test', result: ok },
  { command: 'env', result: ok },
  // Ownership of the exit code.
  { command: 'npm test | tee log; npm run lint', result: failed },
  { command: 'npm run lint; npm test', result: failed },
  { command: 'npm run lint; npm test', result: { exitCode: 1, output: '✖ 1 problem (1 error, 0 warnings)' } },
  { command: 'npm test && echo ok || echo bad', result: ok },
  { command: 'npm test && npm run lint && npm run build', result: { exitCode: 2, output: 'Tests 3 passed\n✓ built in 2s' } },
  { command: 'npm test | grep x && npm run lint', result: failed },
  { command: 'set -euo pipefail\nnpm test | tee x', result: failed },
  { command: 'npm test |& tail', result: { exitCode: 0, output: 'FAIL' } },
  { command: 'npm test & npm run lint', result: failed },
  { command: 'npm test & npm run lint', result: { exitCode: null, output: '' } },
  { command: 'npm test; npm run lint &', result: ok },
  { command: 'npm run lint\nnpm test', result: { exitCode: 3, output: 'All checks passed!' } },
  { command: 'cd a\nnpm test', result: ok, dir: '/x' },
  { command: 'npm test |', result: failed },
  { command: 'npm test', result: { exitCode: -1, output: '' } },
  { command: 'tsc && vite build && vitest', result: { exitCode: 1, output: 'error TS2: x\n Tests 4 passed' } },
  { command: 'npm test', result: { exitCode: null, output: `Tests 3 passed\n${'x'.repeat(20_000)}` } },
  { command: 'npm test', result: { exitCode: null, output: `${'x'.repeat(20_000)}\n\u001b[1mFAIL\u001b[22m src/a.test.ts` } },
  { command: 'echo pipefail; npm test | tail', result: failed },
  { command: 'echo nopipefail; npm test | tail', result: failed },
  { command: 'cat x | vitest', result: failed },
  // Package scripts through a lookup: cd, depth limits, cycles, args, folders.
  {
    command: 'cd app && npm run check',
    result: ok,
    dir: '/repo',
    scripts: { '/repo/app': { check: 'npm run typecheck && npm run lint && vitest run', typecheck: 'tsc -b', lint: 'eslint .', verify: 'node scripts/verify.js' } }
  },
  { command: 'npm run verify', result: ok, dir: '/repo/app', scripts: { '/repo/app': { verify: 'node scripts/verify.js' } } },
  { command: 'npm run a', result: ok, scripts: { '/': { a: 'npm run a' } } },
  { command: 'npm run a', result: ok, scripts: { '/': { a: 'npm run b', b: 'npm run c', c: 'npm run d', d: 'vitest' } } },
  { command: 'npm run a', result: ok, scripts: { '/': { a: 'npm run b', b: 'npm run c', c: 'vitest' } } },
  { command: 'npm run a', result: ok, scripts: { '/': { a: 'npm run b', b: 'vitest' } } },
  { command: 'npm run test-all', result: ok, scripts: { '/': { 'test-all': 'npm run b', b: 'npm run c', c: 'npm run d', d: 'eslint .' } } },
  { command: "sh -c 'npm run a'", result: ok, scripts: { '/': { a: 'npm run b', b: 'npm run c', c: 'eslint .' } } },
  { command: "sh -c \"sh -c 'npm run a'\"", result: ok, scripts: { '/': { a: 'eslint .' } } },
  { command: "sh -c \"sh -c 'sh -c npm\\ run\\ a'\"", result: ok, scripts: { '/': { a: 'eslint .' } } },
  { command: 'npm run check -- src/a', result: ok, scripts: { '/': { check: 'vitest run && eslint .' } } },
  { command: 'npm run check -- --reporter dot', result: ok, scripts: { '/': { check: 'vitest run && eslint .' } } },
  { command: 'npm run check', result: ok, scripts: { '/': { check: 'vitest run a.test.ts && tsc' } } },
  { command: 'npm run lint', result: ok, scripts: { '/': { lint: 'echo nothing' } } },
  { command: 'npm run lint', result: ok, scripts: { '/': {} } },
  { command: 'npm --prefix web run check', result: ok, dir: '/repo', scripts: { '/repo/web': { check: 'tsc' } } },
  { command: 'npm --prefix=/abs/web/ run check', result: ok, dir: '/repo', scripts: { '/abs/web': { check: 'tsc' } } },
  { command: 'pnpm -C ../other check', result: ok, dir: '/repo/app', scripts: { '/repo/other': { check: 'jest' } } },
  { command: 'pnpm -C ~/x check', result: ok, dir: '/repo', scripts: { '~/x': { check: 'jest' } } },
  { command: 'cd / && npm run x', result: ok, dir: '/repo', scripts: { '/': { x: 'cargo test' } } },
  { command: 'cd sub; npm run x', result: ok, dir: '/r', scripts: { '/r/sub': { x: 'cd .. && npm run y' }, '/r': { y: 'pytest' } } },
  { command: 'cd sub || npm run x', result: ok, dir: '/r', scripts: { '/r/sub': { x: 'pytest' }, '/r': { x: 'ruff check' } } },
  { command: 'npm run x', result: ok, dir: '/r', scripts: { '/r': { x: 'cd a | npm run y', y: 'tsc' }, '/r/a': { y: 'eslint' } } },
  { command: 'npm run build', result: { exitCode: 1, output: '' }, scripts: { '/': { build: 'tsc && vite build && vitest run' } } },
  { command: 'yarn ci', result: ok, scripts: { '/': { ci: 'yarn lint && yarn test:unit', lint: 'biome check .', 'test:unit': 'vitest run' } } },
  { command: 'bun run 测试', result: ok, scripts: { '/': { 测试: 'bun test' } } },
  { command: 'npm run toString', result: ok, scripts: { '/': { a: 'b' } } },
  { command: 'npm run constructor', result: ok, scripts: { '/': { a: 'b' } } },
  { command: 'npm run x', result: ok, scripts: { '/': { x: 'npm run x && vitest' } } }
]

function lookup(table: Scripts | undefined) {
  if (!table) return undefined
  return (dir: string) => (Object.hasOwn(table, dir) ? table[dir] : undefined)
}

function compute() {
  return withoutRepeatedCases({
    note: 'Generated by src/shared/check-commands.vectors.test.ts from src/shared/check-commands.ts. Strings are packed (⟦count×unit⟧) and outputs are Swift strings (a lone surrogate is U+FFFD).',
    splitShell: SPLIT.map((command) => ({ command, out: splitShell(command) })),
    kindOfName: NAMES.map((name) => ({ name, out: kindOfName(name) })),
    outputVerdict: packRuns(verdictCases.map(({ kind, output }) => ({ kind, output, out: outputVerdict(kind, output) ?? null }))) as unknown[],
    checkRunsOf: packRuns(
      RUNS.map(({ command, result, dir, scripts }, i) => ({
        command,
        result,
        at: 1000 + i,
        dir: dir ?? '/',
        ...(scripts ? { scripts } : {}),
        out: swiftStrings(checkRunsOf(command, result, 1000 + i, dir ?? '/', lookup(scripts)))
      }))
    ) as unknown[]
  })
}

describe('check-commands vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/check-commands.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
