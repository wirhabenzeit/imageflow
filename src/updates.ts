export type UpdateState = {
  status: 'initializing' | 'idle' | 'checking' | 'downloading' | 'ready' | 'current' | 'error' | 'unavailable';
  message?: string;
  /** The update could not be installed: Settings offers the page to download it from. */
  byHand?: boolean;
  release?: string;
  installedVersion?: string;
  dismissed?: boolean;
  notice?: boolean;
};
