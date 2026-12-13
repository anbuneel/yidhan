import js from '@eslint/js'
import globals from 'globals'
import reactHooks from 'eslint-plugin-react-hooks'
import reactRefresh from 'eslint-plugin-react-refresh'
import tseslint from 'typescript-eslint'
import { defineConfig, globalIgnores } from 'eslint/config'

export default defineConfig([
  globalIgnores(['dist', 'android', 'ios', 'coverage', 'supabase/functions', '.review', '.claude']),
  {
    files: ['**/*.{ts,tsx}'],
    extends: [
      js.configs.recommended,
      tseslint.configs.recommended,
      reactHooks.configs.flat.recommended,
      reactRefresh.configs.vite,
    ],
    languageOptions: {
      ecmaVersion: 2020,
      globals: globals.browser,
    },
  },
  // Disable React hooks rules for Playwright E2E tests
  {
    files: ['e2e/**/*.ts'],
    rules: {
      'react-hooks/rules-of-hooks': 'off',
      'react-refresh/only-export-components': 'off',
    },
  },
  // react-hooks 7.x introduced React Compiler-oriented rules that don't apply to this project.
  // - refs: intentionally used for stale-closure workarounds (activeNoteIdRef.current = noteId during render)
  // - immutability / preserve-manual-memoization: React Compiler rules; this project doesn't use the compiler
  // - set-state-in-effect: flags the documented "adjusting state during render" pattern (React 19 idiom)
  {
    files: ['src/**/*.{ts,tsx}'],
    rules: {
      'react-hooks/refs': 'off',
      'react-hooks/immutability': 'off',
      'react-hooks/preserve-manual-memoization': 'off',
      'react-hooks/set-state-in-effect': 'off',
      'react-hooks/purity': 'off',
      'no-restricted-exports': ['error', { restrictedNamedExports: ['searchNotesOffline', 'searchDecryptedNotes'] }],
    },
  },
  // Sentry loads after `load` (item 61, step 2). A static import of @sentry/react in the
  // entry path brings all 85 KB of it back; report through src/utils/monitoring.ts.
  {
    files: ['src/**/*.{ts,tsx}'],
    ignores: ['src/utils/sentryClient.ts', 'src/utils/sentryReplay.ts', 'src/**/*.test.{ts,tsx}'],
    rules: {
      '@typescript-eslint/no-restricted-imports': ['error', {
        paths: [{
          name: '@sentry/react',
          message: 'Report through src/utils/monitoring.ts; Sentry is loaded after the load event.',
          allowTypeImports: true,
        }],
      }],
    },
  },
])
