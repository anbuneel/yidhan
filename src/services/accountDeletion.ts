import { supabase } from '../lib/supabase';
import type { DbAccountDeletionRequest } from '../types/database';

type AccountDeletionServiceResult = {
  request: DbAccountDeletionRequest | null;
  error: Error | null;
};

type ConfirmationResponse = {
  confirmationToken?: string;
  expiresAt?: string;
  otpSent?: boolean;
};

type ConfirmationResult = {
  confirmationToken: string | null;
  expiresAt: string | null;
  error: Error | null;
};

const ACTIVE_ACCOUNT_DELETION_STATUSES = new Set<DbAccountDeletionRequest['status']>([
  'pending',
  'processing',
  'failed',
]);

const ACCOUNT_DELETION_ALREADY_PROCESSING_CODE = '55000';

export const ACCOUNT_DELETION_ALREADY_PROCESSING_MESSAGE =
  "Your account is already being deleted, so this can't be cancelled.";

class AccountDeletionError extends Error {
  readonly code: string | null;

  constructor(message: string, code: string | null = null) {
    super(message);
    this.name = 'AccountDeletionError';
    this.code = code;
  }
}

export function isAccountDeletionAlreadyProcessingError(
  error: Error | null | undefined
): boolean {
  if (!error) return false;
  const code = 'code' in error ? (error as { code?: unknown }).code : undefined;
  return code === ACCOUNT_DELETION_ALREADY_PROCESSING_CODE;
}

function toError(error: unknown, fallback: string): Error {
  if (error instanceof Error) return error;
  if (error && typeof error === 'object' && 'message' in error) {
    const message = String((error as { message: unknown }).message);
    const code =
      'code' in error && typeof (error as { code: unknown }).code === 'string'
        ? (error as { code: string }).code
        : null;
    return new AccountDeletionError(message || fallback, code);
  }
  return new Error(fallback);
}

export function isActiveAccountDeletionRequest(
  request: DbAccountDeletionRequest | null
): request is DbAccountDeletionRequest {
  return Boolean(
    request &&
    request.cancelled_at === null &&
    ACTIVE_ACCOUNT_DELETION_STATUSES.has(request.status)
  );
}

export async function fetchAccountDeletionRequest(): Promise<AccountDeletionServiceResult> {
  const { data, error } = await supabase
    .from('account_deletion_requests')
    .select('*')
    .maybeSingle();

  if (error) {
    return { request: null, error: toError(error, 'Could not load account deletion status') };
  }

  return { request: data, error: null };
}

export async function requestAccountDeletion(
  confirmationToken: string
): Promise<AccountDeletionServiceResult> {
  const { data, error } = await supabase.rpc('request_account_deletion', {
    confirmation_token: confirmationToken,
  });

  if (error) {
    return { request: null, error: toError(error, 'Could not request account deletion') };
  }

  return { request: data, error: null };
}

export async function cancelAccountDeletion(): Promise<AccountDeletionServiceResult> {
  const { data, error } = await supabase.rpc('cancel_account_deletion');

  if (error) {
    return { request: null, error: toError(error, 'Could not cancel account deletion') };
  }

  return { request: data, error: null };
}

export async function confirmAccountDeletionWithPassword(
  password: string
): Promise<ConfirmationResult> {
  const { data, error } = await supabase.functions.invoke<ConfirmationResponse>(
    'confirm-sensitive-action',
    {
      body: {
        action: 'account_deletion',
        method: 'password',
        password,
      },
    }
  );

  if (error) {
    return {
      confirmationToken: null,
      expiresAt: null,
      error: toError(error, 'Could not confirm account deletion'),
    };
  }

  if (!data?.confirmationToken || !data.expiresAt) {
    return {
      confirmationToken: null,
      expiresAt: null,
      error: new Error('Could not confirm account deletion'),
    };
  }

  return {
    confirmationToken: data.confirmationToken,
    expiresAt: data.expiresAt,
    error: null,
  };
}

export async function startAccountDeletionEmailOtp(): Promise<{ success: boolean; error: Error | null }> {
  const { data, error } = await supabase.functions.invoke<ConfirmationResponse>(
    'confirm-sensitive-action',
    {
      body: {
        action: 'account_deletion',
        method: 'email_otp_start',
      },
    }
  );

  if (error) {
    return { success: false, error: toError(error, 'Could not send verification code') };
  }

  if (!data?.otpSent) {
    return { success: false, error: new Error('Could not send verification code') };
  }

  return { success: true, error: null };
}

export async function confirmAccountDeletionWithEmailOtp(
  otp: string
): Promise<ConfirmationResult> {
  const { data, error } = await supabase.functions.invoke<ConfirmationResponse>(
    'confirm-sensitive-action',
    {
      body: {
        action: 'account_deletion',
        method: 'email_otp_verify',
        otp,
      },
    }
  );

  if (error) {
    return {
      confirmationToken: null,
      expiresAt: null,
      error: toError(error, 'Could not verify code'),
    };
  }

  if (!data?.confirmationToken || !data.expiresAt) {
    return {
      confirmationToken: null,
      expiresAt: null,
      error: new Error('Could not verify code'),
    };
  }

  return {
    confirmationToken: data.confirmationToken,
    expiresAt: data.expiresAt,
    error: null,
  };
}
