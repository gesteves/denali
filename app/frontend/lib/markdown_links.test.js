import { describe, it, expect } from 'vitest';
import { render } from './markdown_links';

describe('render', () => {
  it('reduces an inline link to its words', () => {
    expect(render('See [the post](https://example.com/a) today')).toBe('See the post today');
  });

  it('resolves a reference link from its definition, and takes the definition out', () => {
    expect(render('See [the post][1]\n\n[1]: https://example.com/a')).toBe('See the post');
  });

  it('lets the words name the definition, whatever their case', () => {
    expect(render('Read [The Post] and [the post][]\n[the post]: https://example.com')).toBe('Read The Post and the post');
  });

  it('leaves brackets that aren’t a link as they are', () => {
    expect(render('An [aside] and [words][missing]')).toBe('An [aside] and [words][missing]');
  });

  it('leaves a link with no words alone', () => {
    expect(render('Nothing [](https://example.com) here')).toBe('Nothing [](https://example.com) here');
  });

  it('only takes http and https addresses', () => {
    expect(render('[mail](mailto:someone@example.com)')).toBe('[mail](mailto:someone@example.com)');
    expect(render('[note]: not-a-url')).toBe('[note]: not-a-url');
  });

  it('copes with nothing', () => {
    expect(render('')).toBe('');
    expect(render(null)).toBe('');
    expect(render(undefined)).toBe('');
  });
});
