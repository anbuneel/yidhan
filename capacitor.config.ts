import type { CapacitorConfig } from '@capacitor/cli';

const config: CapacitorConfig = {
  appId: 'com.yidhan.app',
  appName: 'Yidhan',
  webDir: 'dist',
  // Capacitor is Android-only. ios/ holds the native SwiftUI app, and the CLI treats any
  // existing ios.path folder as an added platform, so `npx cap sync` would write into it.
  // This path never exists, so the CLI skips iOS.
  ios: {
    path: 'capacitor-ios-unused',
  },
  android: {
    backgroundColor: '#151C18', // Dark theme page (src/themes/dark.ts)
    allowMixedContent: false,
    captureInput: true,
    webContentsDebuggingEnabled: false,
  },
  server: {
    // Uncomment for live reload during development:
    // url: 'http://YOUR_LOCAL_IP:5173',
    // cleartext: true,
    androidScheme: 'https',
  },
  plugins: {
    SplashScreen: {
      launchShowDuration: 2000,
      backgroundColor: '#151C18',
      showSpinner: false,
      launchAutoHide: true,
    },
  },
};

export default config;
