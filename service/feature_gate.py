"""The one place that answers "may this module run right now?".

The settings document holds the user's module switch; the dispatch gate and the
background tick hooks must agree on what it means. Two independent readers
would drift — the gate would refuse a command while its own timer kept firing,
and the settings page would be lying about what "off" does.

``enabled_modules`` returns ``None`` when the document has no ``features`` group
at all. That is the upgraded-file case and it means "unconstrained": treating an
absent group as "everything off" would make an upgraded install lose every
feature on first launch.
"""


def enabled_modules(store):
    """The module ids switched on, or ``None`` when nothing constrains them."""
    settings = getattr(store, 'settings', None)
    if not isinstance(settings, dict):
        return None
    features = settings.get('features')
    if not isinstance(features, dict):
        return None
    enabled = features.get('enabled')
    if not isinstance(enabled, list):
        return None
    return frozenset(enabled)


def module_enabled(store, module):
    """True when ``module`` may answer and run.

    A module name that is not in the stored list is off; an unconstrained
    document leaves everything on.
    """
    enabled = enabled_modules(store)
    if enabled is None:
        return True
    return module in enabled
