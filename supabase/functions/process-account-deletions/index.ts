import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
import { createSentryReporter } from './sentry.ts';
import { runWorker, type WorkerDbClient } from './worker.ts';

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type, x-account-deletion-secret',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      ...corsHeaders,
      'Content-Type': 'application/json',
    },
  });
}

function getEnv(name: string): string {
  const value = Deno.env.get(name);
  if (!value) {
    throw new Error(`Missing required environment variable: ${name}`);
  }
  return value;
}

function constantTimeEquals(a: string, b: string): boolean {
  const encoder = new TextEncoder();
  const left = encoder.encode(a);
  const right = encoder.encode(b);
  if (left.length !== right.length) return false;
  let diff = 0;
  for (let i = 0; i < left.length; i += 1) {
    diff |= left[i] ^ right[i];
  }
  return diff === 0;
}

async function parseRequestOptions(req: Request): Promise<{ testAlert: boolean }> {
  try {
    const text = await req.text();
    if (!text.trim()) return { testAlert: false };
    const parsed = JSON.parse(text) as { testAlert?: unknown };
    return { testAlert: parsed?.testAlert === true };
  } catch {
    return { testAlert: false };
  }
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }

  if (req.method !== 'POST') {
    return jsonResponse({ error: 'Method not allowed' }, 405);
  }

  const reporter = createSentryReporter({
    dsn: Deno.env.get('SENTRY_DSN'),
    environment: Deno.env.get('SENTRY_ENVIRONMENT'),
    monitorSlug: Deno.env.get('SENTRY_CRON_MONITOR_SLUG'),
    schedule: Deno.env.get('SENTRY_CRON_SCHEDULE'),
  });

  try {
    const configuredSecret = getEnv('PROCESS_ACCOUNT_DELETIONS_SECRET');
    const suppliedSecret = req.headers.get('x-account-deletion-secret');

    if (!suppliedSecret || !constantTimeEquals(suppliedSecret, configuredSecret)) {
      return jsonResponse({ error: 'Unauthorized' }, 401);
    }

    const supabaseUrl = getEnv('SUPABASE_URL');
    const serviceRoleKey = getEnv('SUPABASE_SERVICE_ROLE_KEY');
    const workerId = crypto.randomUUID();
    const client = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    }) as unknown as WorkerDbClient;

    const options = await parseRequestOptions(req);
    const result = await runWorker({ client, reporter, workerId }, options);
    return jsonResponse(result.body, result.status);
  } catch {
    console.error('process-account-deletions failed', {
      code: 'account_deletion_worker_error',
    });
    await reporter.sendAlert('account_deletion_worker_error', 'error', {
      worker_errors: 1,
    });
    return jsonResponse({ error: 'Unexpected account deletion worker failure' }, 500);
  }
});
