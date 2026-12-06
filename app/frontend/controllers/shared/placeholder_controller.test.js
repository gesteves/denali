import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest';
import { Application } from '@hotwired/stimulus';
import { morphElements } from '@hotwired/turbo';
import PlaceholderController from './placeholder_controller';

describe('PlaceholderController', () => {
  let application;
  let element;
  let rafCallback;

  beforeEach(() => {
    rafCallback = null;
    global.requestAnimationFrame = vi.fn(cb => {
      rafCallback = cb;
      return 1;
    });

    document.body.innerHTML = `
      <img data-controller="placeholder"
           class="placeholder"
           src="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7">
    `;

    element = document.querySelector('[data-controller="placeholder"]');
  });

  afterEach(() => {
    if (application) {
      application.stop();
    }
    document.body.innerHTML = '';
    vi.clearAllMocks();
  });

  function markImageAsLoaded () {
    Object.defineProperty(element, 'complete', { value: true, configurable: true });
    Object.defineProperty(element, 'naturalWidth', { value: 100, configurable: true });
    Object.defineProperty(element, 'naturalHeight', { value: 100, configurable: true });
  }

  function markImageAsNotLoaded () {
    Object.defineProperty(element, 'complete', { value: false, configurable: true, writable: true });
    Object.defineProperty(element, 'naturalWidth', { value: 0, configurable: true, writable: true });
    Object.defineProperty(element, 'naturalHeight', { value: 0, configurable: true, writable: true });
  }

  function startApplication () {
    application = Application.start();
    application.register('placeholder', PlaceholderController);
  }

  describe('already-loaded image', () => {
    it('removes placeholder class immediately via rAF on connect', async () => {
      markImageAsLoaded();
      startApplication();
      await new Promise(resolve => setTimeout(resolve, 0));

      expect(global.requestAnimationFrame).toHaveBeenCalled();
      expect(element.classList.contains('placeholder')).toBe(true);

      rafCallback();
      expect(element.classList.contains('placeholder')).toBe(false);
    });
  });

  describe('not-yet-loaded image', () => {
    it('removes placeholder class when load event fires', async () => {
      markImageAsNotLoaded();
      startApplication();
      await new Promise(resolve => setTimeout(resolve, 0));

      expect(element.classList.contains('placeholder')).toBe(true);
      expect(global.requestAnimationFrame).not.toHaveBeenCalled();

      markImageAsLoaded();
      element.dispatchEvent(new Event('load'));

      expect(global.requestAnimationFrame).toHaveBeenCalled();
      rafCallback();
      expect(element.classList.contains('placeholder')).toBe(false);
    });
  });

  // A Turbo page refresh morphs the image and puts back the class the controller took off.
  describe('morphed image', () => {
    it('removes the placeholder class again after a morph', async () => {
      element.setAttribute('data-action', 'turbo:morph-element->placeholder#removeBackground');
      markImageAsLoaded();
      startApplication();
      await new Promise(resolve => setTimeout(resolve, 0));
      rafCallback();
      expect(element.classList.contains('placeholder')).toBe(false);

      element.classList.add('placeholder');
      rafCallback = null;
      element.dispatchEvent(new CustomEvent('turbo:morph-element', { bubbles: true }));
      expect(rafCallback).not.toBeNull();
      rafCallback();

      expect(element.classList.contains('placeholder')).toBe(false);
    });
  });

  describe("Turbo's own morph", () => {
    it('removes the placeholder class the morph puts back', async () => {
      element.setAttribute('data-action', 'turbo:morph-element->placeholder#removeBackground');
      markImageAsLoaded();
      startApplication();
      await new Promise(resolve => setTimeout(resolve, 0));
      rafCallback();

      const fromServer = element.cloneNode(true);
      fromServer.className = 'placeholder';
      fromServer.setAttribute('title', 'Now with alt text');
      rafCallback = null;
      morphElements(element, fromServer);
      expect(element.getAttribute('title')).toBe('Now with alt text');
      expect(element.classList.contains('placeholder')).toBe(true);
      expect(rafCallback).not.toBeNull();
      rafCallback();

      expect(element.classList.contains('placeholder')).toBe(false);
    });
  });

  // The admin's entry cards give the image an id that changes with it, so that a morph swaps in a
  // new <img> rather than stretching the old image to the new one's size while it loads.
  describe('a morph to a different image', () => {
    it('replaces the <img> when its id changes', () => {
      document.body.innerHTML = '<a><img id="entry_1_image_placeholder" class="placeholder" width="3" height="2"></a>';
      const container = document.querySelector('a');
      const before = container.querySelector('img');
      const fromServer = container.cloneNode(true);
      fromServer.querySelector('img').id = 'entry_1_image_42';
      fromServer.querySelector('img').setAttribute('height', '4');

      morphElements(container, fromServer);

      expect(container.querySelector('img')).not.toBe(before);
      expect(container.querySelector('img').id).toBe('entry_1_image_42');
    });

    it('keeps the <img> when its id stays', () => {
      document.body.innerHTML = '<a><img id="entry_1_image_42" class="placeholder" width="3" height="2"></a>';
      const container = document.querySelector('a');
      const before = container.querySelector('img');
      const fromServer = container.cloneNode(true);
      fromServer.querySelector('img').setAttribute('title', 'Alt text');

      morphElements(container, fromServer);

      expect(container.querySelector('img')).toBe(before);
    });
  });

  describe('zero natural dimensions', () => {
    it('keeps placeholder class even if complete is true', async () => {
      Object.defineProperty(element, 'complete', { value: true, configurable: true });
      Object.defineProperty(element, 'naturalWidth', { value: 0, configurable: true });
      Object.defineProperty(element, 'naturalHeight', { value: 0, configurable: true });

      startApplication();
      await new Promise(resolve => setTimeout(resolve, 0));

      expect(element.classList.contains('placeholder')).toBe(true);
      expect(global.requestAnimationFrame).not.toHaveBeenCalled();
    });
  });

  describe('rAF timing', () => {
    it('class is still present before rAF fires, removed after', async () => {
      markImageAsLoaded();
      startApplication();
      await new Promise(resolve => setTimeout(resolve, 0));

      expect(element.classList.contains('placeholder')).toBe(true);
      rafCallback();
      expect(element.classList.contains('placeholder')).toBe(false);
    });
  });

  describe('disconnect', () => {
    it('removes load listener when image is not yet loaded', async () => {
      markImageAsNotLoaded();
      startApplication();
      await new Promise(resolve => setTimeout(resolve, 0));

      const controller = application.getControllerForElementAndIdentifier(element, 'placeholder');
      const removeEventListenerSpy = vi.spyOn(element, 'removeEventListener');

      controller.disconnect();

      expect(removeEventListenerSpy).toHaveBeenCalledWith('load', expect.any(Function));
      expect(controller.onLoad).toBeNull();
    });

    it('is a no-op when image was already loaded', async () => {
      markImageAsLoaded();
      startApplication();
      await new Promise(resolve => setTimeout(resolve, 0));

      const controller = application.getControllerForElementAndIdentifier(element, 'placeholder');
      const removeEventListenerSpy = vi.spyOn(element, 'removeEventListener');

      controller.disconnect();

      expect(removeEventListenerSpy).not.toHaveBeenCalled();
    });

    it('load event after disconnect does not remove placeholder', async () => {
      markImageAsNotLoaded();
      startApplication();
      await new Promise(resolve => setTimeout(resolve, 0));

      const controller = application.getControllerForElementAndIdentifier(element, 'placeholder');
      controller.disconnect();

      markImageAsLoaded();
      element.dispatchEvent(new Event('load'));

      expect(global.requestAnimationFrame).not.toHaveBeenCalled();
      expect(element.classList.contains('placeholder')).toBe(true);
    });
  });
});
