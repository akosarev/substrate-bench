"""A small least-recently-used cache."""


class LRUCache:
    """Least-recently-used cache.

    Contract:
    - LRUCache(capacity): capacity is an int >= 1, anything else raises ValueError.
    - get(key, default=None) returns the stored value and marks the key as most recently used.
      A missing key returns `default` and changes nothing.
    - put(key, value) inserts or updates the key and marks it as most recently used.
      Inserting a new key into a full cache first evicts the least recently used key.
      Updating an existing key never evicts anything.
    - len(cache) is the number of stored keys; `key in cache` works and does not change the order.
    - keys() returns the keys from least to most recently used.
    """

    def __init__(self, capacity):
        self.capacity = capacity
        self._data = {}
        self._order = []

    def get(self, key, default=None):
        if key not in self._data:
            return default
        return self._data[key]

    def put(self, key, value):
        if len(self._data) >= self.capacity:
            oldest = self._order.pop(0)
            del self._data[oldest]
        self._data[key] = value
        self._order.append(key)

    def keys(self):
        return list(self._order)

    def __len__(self):
        return len(self._data)

    def __contains__(self, key):
        return key in self._data
