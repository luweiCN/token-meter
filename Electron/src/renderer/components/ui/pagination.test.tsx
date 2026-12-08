// @vitest-environment jsdom
import { fireEvent, render, screen, within } from '@testing-library/react';
import { afterEach, expect, it, vi } from 'vitest';
import { Pagination } from './pagination.js';

afterEach(() => vi.restoreAllMocks());

it('provides compact, localized page navigation and an accurate final page range', () => {
  vi.spyOn(navigator, 'language', 'get').mockReturnValue('en');
  const change = vi.fn();
  const { rerender } = render(<Pagination page={0} pageSize={15} total={259} onPageChange={change} />);
  const navigation = within(screen.getByRole('navigation', { name: 'Pagination' }));
  expect(navigation.getByText('1–15 of 259')).toBeTruthy();
  expect(navigation.getByRole('button', { name: 'Previous page' })).toHaveProperty('disabled', true);
  expect(navigation.getByRole('button', { name: 'Page 1' }).getAttribute('aria-current')).toBe('page');
  expect(navigation.queryByRole('button', { name: 'Page 9' })).toBeNull();
  fireEvent.click(navigation.getByRole('button', { name: 'Page 18' }));
  expect(change).toHaveBeenCalledWith(17);
  rerender(<Pagination page={17} pageSize={15} total={259} onPageChange={change} />);
  expect(navigation.getByText('256–259 of 259')).toBeTruthy();
  expect(navigation.getByRole('button', { name: 'Next page' })).toHaveProperty('disabled', true);
});
