# GitHub OAuth Setup Guide

This guide walks through configuring GitHub OAuth for Yidhan.

## Prerequisites

- GitHub account
- Access to Supabase Dashboard

## Step 1: Create GitHub OAuth App

1. Go to **GitHub** → **Settings** → **Developer settings** → **OAuth Apps**
   - Direct link: https://github.com/settings/developers

2. Click **"New OAuth App"**

3. Fill in the form:
   | Field | Value |
   |-------|-------|
   | **Application name** | `Yidhan` |
   | **Homepage URL** | `https://yidhan.vercel.app` |
   | **Authorization callback URL** | `https://<your-supabase-project>.supabase.co/auth/v1/callback` |

   > Replace `<your-supabase-project>` with your actual Supabase project reference (found in Supabase Dashboard → Settings → API)

4. Click **"Register application"**

5. Copy the **Client ID** (shown immediately)

6. Click **"Generate a new client secret"** and copy it
   > **Important:** Save this secret securely - you won't be able to see it again!

## Step 2: Configure Supabase

1. Go to **Supabase Dashboard** → **Authentication** → **Providers**

2. Find **GitHub** in the list and click to expand

3. Toggle **Enable Sign in with GitHub** to ON

4. Enter your credentials:
   | Field | Value |
   |-------|-------|
   | **Client ID** | (paste from GitHub) |
   | **Client Secret** | (paste from GitHub) |

5. Click **Save**

## Step 3: Update Redirect URLs (if needed)

In Supabase Dashboard → **Authentication** → **URL Configuration**:

1. Ensure **Site URL** is set to: `https://yidhan.vercel.app`

2. Add to **Redirect URLs**:
   - `https://yidhan.vercel.app` (production)
   - `http://localhost:5173` (local development)

## Step 3b: The iPhone app's redirect URL

The iPhone app (`ios/`, session 169-2) signs in with Google and GitHub through
`ASWebAuthenticationSession` with PKCE. Supabase sends the browser sheet back to
`com.yidhan.app://auth-callback`. Supabase refuses a `redirect_to` that is not on its list,
so add it once, by hand, before the first build that offers the buttons:

1. Supabase Dashboard → **Authentication** → **URL Configuration** → **Redirect URLs**.
2. Add exactly `com.yidhan.app://auth-callback`. No trailing slash, no wildcard.
3. Save. The Site URL and the web entries stay as they are.

This one entry covers both Google and GitHub. Nothing changes in the GitHub OAuth app or the
Google client: their callback stays `https://<project>.supabase.co/auth/v1/callback`. No
client ID or secret goes into the app.

**Check the live flow on a phone** (owner only; it needs a signed build):

1. Install a build that has `Local.xcconfig` set (`docs/setup/ios-build.md`).
2. On the sign-in screen, tap **Google**. A sheet opens on Google's account page. It does
   not show Safari's saved Google sign-in: the sheet is ephemeral on purpose.
3. Sign in with a test account that already has a passphrase. The sheet closes and the
   app shows "Unlock your notes". It must not unlock by itself.
4. Unlock with the passphrase. Lock, sign out, then do the same with **GitHub**.
5. Tap **Google**, then close the sheet with **Cancel**. The app stays on sign-in and
   shows no message.
6. Sign in with an account that has no passphrase: the app shows "Finish setup on the web".
7. If the sheet stays open on the Yidhan website instead of closing, Supabase did not
   accept the redirect URL and fell back to the Site URL: step 2 above is missing or
   misspelled.

## Step 3c: The Android app's redirect URL

The Android app (`android/`, plan session K6-2) opens Google and GitHub in a Custom Tab and
comes back to the same address as the iPhone: `com.yidhan.app://auth-callback`. If step 3b is
done, there is nothing to add. If not, do step 3b once; it covers both apps.

**Check the live flow on an emulator or a phone:**

1. Run a build that knows the Supabase project (`docs/setup/android-build.md`, "The Supabase
   project"), on a device with Chrome.
2. Tap **Google**. A browser tab opens over the app. Sign in with a test account that already
   has a passphrase. The tab closes and the app shows "Unlock your notes".
3. Unlock, lock, sign out. Do the same with **GitHub**.
4. Tap **Google**, then close the tab. The app is back on sign-in and shows no message.
5. Tap **GitHub**, open another app, then open Yidhan from its icon. The tab is still there.
6. Sign in with an account that has no passphrase: the app shows "Finish setup on the web".
7. If the tab stays on the Yidhan website, Supabase did not accept the redirect URL.

## Step 4: Test the Integration

1. Start the dev server: `npm run dev`
2. Navigate to the login page
3. Click the **GitHub** button
4. Authorize the app on GitHub
5. You should be redirected back and logged in

## Troubleshooting

### "Redirect URI mismatch" error
- Verify the callback URL in GitHub matches exactly: `https://<project>.supabase.co/auth/v1/callback`
- Check for trailing slashes or typos

### User not redirecting back after auth
- Ensure `window.location.origin` is in Supabase's Redirect URLs
- Check browser console for errors

### GitHub shows "Application suspended"
- Verify your OAuth App is still active in GitHub Developer Settings
- Regenerate client secret if needed

## Security Notes

- Never commit Client ID or Secret to version control
- Client Secret should only be stored in Supabase (server-side)
- The frontend code only triggers the OAuth flow - credentials stay secure
