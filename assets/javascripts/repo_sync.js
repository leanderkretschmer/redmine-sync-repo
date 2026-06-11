/* Repo Sync – show/hide auth fields based on selected auth type */
(function () {
  'use strict';

  function init() {
    var form = document.getElementById('repo-sync-form');
    if (!form) return;

    var httpsFields = document.getElementById('repo-sync-https-fields');
    var sshFields   = document.getElementById('repo-sync-ssh-fields');

    function updateVisibility() {
      var selected = form.querySelector('input[name="repo_sync[auth_type]"]:checked');
      var type = selected ? selected.value : 'none';

      if (httpsFields) httpsFields.style.display = (type === 'https') ? '' : 'none';
      if (sshFields)   sshFields.style.display   = (type === 'ssh')   ? '' : 'none';
    }

    form.querySelectorAll('input[name="repo_sync[auth_type]"]').forEach(function (radio) {
      radio.addEventListener('change', updateVisibility);
    });

    updateVisibility();
  }

  /* Support both DOMContentLoaded (fresh page) and Turbolinks/Turbo page transitions */
  document.addEventListener('DOMContentLoaded', init);
  document.addEventListener('turbolinks:load', init);
  document.addEventListener('turbo:load', init);
}());
