import { Controller } from '@hotwired/stimulus';
import { sendNotification } from '../../lib/utils';

/**
 * Controls setting the focal point on photos.
 * @extends Controller
 */
export default class extends Controller {
  static targets = ['focalMarker', 'focalX', 'focalY', 'thumbnail'];
  static values = {
    focalX: Number,
    focalY: Number,
    endpoint: String
  }

  connect () {
    this.showFocalPoint();
    this.csrfToken = document.querySelector('[name=csrf-token]').getAttribute('content');
  }

  /**
   * Positions the focal point marker on the correct position on top of the photo,
   * and displays it.
   */
  showFocalPoint () {
    if (!this.hasFocalXValue || !this.hasFocalYValue) {
      return;
    }

    const { offsetWidth, offsetHeight } = this.thumbnailTarget;
    this.focalMarkerTarget.style.top  = `${(offsetHeight * this.focalYValue) - 50}px`;
    this.focalMarkerTarget.style.left = `${(offsetWidth  * this.focalXValue) - 50}px`;
    this.focalMarkerTarget.classList.remove('is-hidden');
  }

  /**
   * Calculates the focal point for the photo based on where the user clicked on
   * the thumbnail.
   * @param {Event} event A click event from the photo's thumbnail.
   */
  setFocalPoint (event) {
    event.preventDefault();
    const { top, left } = this.thumbnailTarget.getBoundingClientRect();
    const { offsetWidth, offsetHeight} = this.thumbnailTarget;
    const focalX = (event.pageX - (window.scrollX + left))/offsetWidth;
    const focalY = (event.pageY - (window.scrollY + top))/offsetHeight;

    this.focalXValue = focalX;
    this.focalYValue = focalY;
    if (this.hasFocalXTarget) {
      this.focalXTarget.value = focalX;
    }
    if (this.hasFocalYTarget) {
      this.focalYTarget.value = focalY;
    }
    if (this.hasEndpointValue) {
      this.updateFocalPoint();
    }

    this.showFocalPoint();
  }

  /**
   * Updates the focal point in the backend.
   */
  async updateFocalPoint () {
    const formData = new FormData();

    formData.append('photo[focal_x]', this.focalXValue);
    formData.append('photo[focal_y]', this.focalYValue);

    try {
      const response = await fetch(this.endpointValue, {
        method: 'POST',
        headers: new Headers({ 'X-CSRF-Token': this.csrfToken }),
        credentials: 'include',
        body: formData
      });
      if (!response.ok) throw new Error(`Responded with ${response.status}`);
      const json = await response.json();
      sendNotification(json.message, json.status);
    } catch {
      // Refused, or never answered: either way the marker now shows a point that wasn't saved.
      sendNotification('The focal point couldn’t be updated.', 'danger');
    }
  }
}
