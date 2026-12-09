// @vitest-environment jsdom
import { fireEvent, render, screen } from '@testing-library/react';
import { afterEach, expect, it, vi } from 'vitest';
import { Layout } from './Layout.js';

afterEach(() => {
  localStorage.clear();
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
});

it('persists desktop sidebar changes and defaults to the navigation rail in narrow windows', () => {
  vi.spyOn(navigator, 'language', 'get').mockReturnValue('en');
  let narrow = false;
  vi.stubGlobal('matchMedia', (query: string) => ({ matches: narrow && query === '(width < 960px)', addEventListener: vi.fn(), removeEventListener: vi.fn() }));
  const content = <Layout route="dashboard" onRoute={vi.fn()} lastScanEpochMs={0} isScanning={false}
    refresh={vi.fn()} refreshing={false} deviceCount={1} quotaAlert={false}>Content</Layout>;
  const { unmount } = render(content);
  const collapse = screen.getByRole('button', { name: 'Collapse sidebar' });
  expect(collapse.getAttribute('aria-expanded')).toBe('true');
  fireEvent.click(collapse);
  expect(screen.getByRole('button', { name: 'Expand sidebar' }).getAttribute('aria-expanded')).toBe('false');
  expect(localStorage.getItem('tm-sidebar')).toBe('collapsed');
  unmount();

  const reopened = render(content);
  fireEvent.click(screen.getByRole('button', { name: 'Expand sidebar' }));
  expect(localStorage.getItem('tm-sidebar')).toBe('expanded');
  reopened.unmount();
  narrow = true;
  render(content);
  expect(screen.getByRole('button', { name: 'Expand sidebar' })).toBeTruthy();
  expect(screen.getByRole('button', { name: 'Overview' }).getAttribute('aria-current')).toBe('page');
});
