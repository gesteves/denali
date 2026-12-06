import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest';
import { Application } from '@hotwired/stimulus';
import { morphElements } from '@hotwired/turbo';

// Mock the utils module before importing the controller
const mockSupportsHover = vi.fn(() => false);
vi.mock('../../lib/utils', () => ({
  supportsHover: () => mockSupportsHover()
}));

import DropdownController from './dropdown_controller';

describe('DropdownController', () => {
  let application;
  let element;

  beforeEach(() => {
    vi.clearAllMocks();

    document.body.innerHTML = `
      <div data-controller="dropdown" class="dropdown">
        <button data-dropdown-target="trigger" aria-expanded="false" data-action="click->dropdown#toggle">Toggle</button>
        <div class="dropdown-menu">
          <a href="/item1">Item 1</a>
          <a href="/item2">Item 2</a>
        </div>
      </div>
    `;

    element = document.querySelector('[data-controller="dropdown"]');
  });

  afterEach(() => {
    application.stop();
    document.body.innerHTML = '';
    vi.clearAllMocks();
  });

  function startApplication() {
    application = Application.start();
    application.register('dropdown', DropdownController);
  }

  function getController() {
    return application.getControllerForElementAndIdentifier(element, 'dropdown');
  }

  describe('connect', () => {
    describe('when device does not support hover (default)', () => {
      beforeEach(() => {
        startApplication();
      });

      it('does not add is-hoverable class', () => {
        expect(element.classList.contains('is-hoverable')).toBe(false);
      });

      it('sets isHoverable based on supportsHover return value', () => {
        const controller = getController();
        // Default mock returns false
        expect(controller.isHoverable).toBe(false);
      });
    });
  });

  // A Turbo page refresh morphs the dropdown to the server's markup, which has neither of the
  // classes the controller manages, without reconnecting it.
  describe('morphing', () => {
    function beforeMorphAttribute (target, attributeName) {
      const event = new CustomEvent('turbo:before-morph-attribute', {
        bubbles: true,
        cancelable: true,
        detail: { attributeName, mutationType: 'update' }
      });
      target.dispatchEvent(event);
      return event;
    }

    beforeEach(() => {
      mockSupportsHover.mockReturnValue(true);
      startApplication();
    });

    it('keeps its classes', () => {
      expect(beforeMorphAttribute(element, 'class').defaultPrevented).toBe(true);
    });

    it('lets its other attributes change', () => {
      expect(beforeMorphAttribute(element, 'title').defaultPrevented).toBe(false);
    });

    it('lets the classes inside it change', () => {
      const trigger = element.querySelector('[data-dropdown-target="trigger"]');
      expect(beforeMorphAttribute(trigger, 'class').defaultPrevented).toBe(false);
    });

    it("keeps them through Turbo's own morph", () => {
      const fromServer = element.cloneNode(true);
      fromServer.className = 'dropdown';
      element.classList.add('is-active');

      morphElements(element, fromServer);

      expect(element.classList.contains('is-hoverable')).toBe(true);
      expect(element.classList.contains('is-active')).toBe(true);
    });

    it('stops listening once disconnected', () => {
      getController().disconnect();

      expect(beforeMorphAttribute(element, 'class').defaultPrevented).toBe(false);
    });
  });

  describe('toggle', () => {
    describe('when device does not support hover', () => {
      beforeEach(() => {
        mockSupportsHover.mockReturnValue(false);
        startApplication();
      });

      it('prevents default event behavior', () => {
        const controller = getController();
        const event = {
          preventDefault: vi.fn(),
          stopPropagation: vi.fn()
        };

        controller.toggle(event);

        expect(event.preventDefault).toHaveBeenCalled();
      });

      it('reflects the menu state on the trigger', () => {
        const controller = getController();
        const event = { preventDefault: vi.fn(), stopPropagation: vi.fn() };
        const trigger = element.querySelector('[data-dropdown-target="trigger"]');

        controller.toggle(event);
        expect(trigger.getAttribute('aria-expanded')).toBe('true');

        controller.close();
        expect(trigger.getAttribute('aria-expanded')).toBe('false');
      });

      it('stops event propagation', () => {
        const controller = getController();
        const event = {
          preventDefault: vi.fn(),
          stopPropagation: vi.fn()
        };

        controller.toggle(event);

        expect(event.stopPropagation).toHaveBeenCalled();
      });

      it('adds is-active class when dropdown is closed', () => {
        const controller = getController();
        const event = {
          preventDefault: vi.fn(),
          stopPropagation: vi.fn()
        };

        controller.toggle(event);

        expect(element.classList.contains('is-active')).toBe(true);
      });

      it('removes is-active class when dropdown is open', () => {
        element.classList.add('is-active');
        const controller = getController();
        const event = {
          preventDefault: vi.fn(),
          stopPropagation: vi.fn()
        };

        controller.toggle(event);

        expect(element.classList.contains('is-active')).toBe(false);
      });

      it('dispatches closeDropdowns event when opening', () => {
        const dispatchSpy = vi.spyOn(document, 'dispatchEvent');
        const controller = getController();
        const event = {
          preventDefault: vi.fn(),
          stopPropagation: vi.fn()
        };

        controller.toggle(event);

        expect(dispatchSpy).toHaveBeenCalledWith(expect.any(CustomEvent));
        const customEvent = dispatchSpy.mock.calls[0][0];
        expect(customEvent.type).toBe('closeDropdowns');
      });

      it('does not dispatch closeDropdowns when closing', () => {
        element.classList.add('is-active');
        const dispatchSpy = vi.spyOn(document, 'dispatchEvent');
        const controller = getController();
        const event = {
          preventDefault: vi.fn(),
          stopPropagation: vi.fn()
        };

        controller.toggle(event);

        expect(dispatchSpy).not.toHaveBeenCalled();
      });
    });

    describe('when device supports hover', () => {
      beforeEach(() => {
        mockSupportsHover.mockReturnValue(true);
        startApplication();
      });

      it('does not toggle is-active class', () => {
        const controller = getController();
        const event = {
          preventDefault: vi.fn(),
          stopPropagation: vi.fn()
        };

        controller.toggle(event);

        expect(element.classList.contains('is-active')).toBe(false);
      });
    });
  });

  describe('close', () => {
    describe('when device does not support hover', () => {
      beforeEach(() => {
        mockSupportsHover.mockReturnValue(false);
        startApplication();
      });

      it('removes is-active class', () => {
        element.classList.add('is-active');
        const controller = getController();

        controller.close();

        expect(element.classList.contains('is-active')).toBe(false);
      });

      it('does nothing when already closed', () => {
        const controller = getController();

        controller.close();

        expect(element.classList.contains('is-active')).toBe(false);
      });
    });

    describe('when device supports hover', () => {
      beforeEach(() => {
        mockSupportsHover.mockReturnValue(true);
        startApplication();
      });

      it('does not remove is-active class (handled by CSS)', () => {
        element.classList.add('is-active');
        const controller = getController();

        controller.close();

        // When hoverable, close() doesn't do anything
        expect(element.classList.contains('is-active')).toBe(true);
      });
    });
  });
});
