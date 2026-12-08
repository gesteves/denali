import { describe, it, expect } from 'vitest';
import { apply } from './typography';

describe('apply', () => {
  it('collapses ellipses, spaced or not', () => {
    expect(apply('Wait...')).toBe('Wait…');
    expect(apply('Wait. . .')).toBe('Wait…');
  });

  it('turns two dashes into an en dash and three into an em dash', () => {
    expect(apply('1--2')).toBe('1–2');
    expect(apply('yes---no')).toBe('yes—no');
    expect(apply('----')).toBe('—-');
  });

  it('leaves quotation marks alone, since they don’t change a count', () => {
    expect(apply('"quoted" and \'single\'')).toBe('"quoted" and \'single\'');
  });

  it('leaves an address untouched', () => {
    expect(apply('See https://example.com/a--b...')).toBe('See https://example.com/a--b…');
  });

  it('still applies the rules to the punctuation after an address', () => {
    expect(apply('(Go to https://example.com/a--b). Then...')).toBe('(Go to https://example.com/a--b). Then…');
  });

  it('leaves a mention untouched', () => {
    expect(apply('Hi @xn--e1afmkfd.example.com -- there')).toBe('Hi @xn--e1afmkfd.example.com – there');
  });

  it('copes with nothing', () => {
    expect(apply('')).toBe('');
    expect(apply(null)).toBe('');
  });

  it('drops a stray placeholder character rather than confusing it with an address', () => {
    expect(apply('a￼b--c')).toBe('ab–c');
  });
});
