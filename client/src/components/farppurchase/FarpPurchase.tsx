import backend from "../../api/backend";
import { LatLng } from "leaflet";
import { useCallback, useEffect, useState } from "react";
import { Popup, useMapEvents } from "react-leaflet";

interface FarpQuote {
  cost: number;
  budget: number;
  error: string | null;
}

const PAD_OPTIONS = [4, 8, 12, 16];

/**
 * Right-click empty terrain to buy a FARP there.
 *
 * Right-clicking a control point still opens the new package dialog; this only
 * reacts to clicks on the bare map.
 */
export default function FarpPurchase() {
  const [location, setLocation] = useState<LatLng | null>(null);
  const [pads, setPads] = useState(8);
  const [quote, setQuote] = useState<FarpQuote | null>(null);
  const [message, setMessage] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  useMapEvents({
    contextmenu: (e) => {
      setLocation(e.latlng);
      setMessage(null);
    },
  });

  const requestQuote = useCallback(() => {
    if (location === null) {
      return;
    }
    setQuote(null);
    backend
      .get<FarpQuote>("/control-points/farp/quote", {
        params: { lat: location.lat, lng: location.lng, helipads: pads },
      })
      .then((response) => setQuote(response.data))
      .catch(() => setMessage("Could not price a FARP here."));
  }, [location, pads]);

  useEffect(requestQuote, [requestQuote]);

  if (location === null) {
    return null;
  }

  const close = () => setLocation(null);

  const buy = () => {
    setBusy(true);
    backend
      .post("/control-points/farp", {
        lat: location.lat,
        lng: location.lng,
        helipads: pads,
      })
      .then(close)
      .catch((error) =>
        setMessage(error?.response?.data?.detail ?? "Purchase failed.")
      )
      .finally(() => setBusy(false));
  };

  return (
    <Popup position={location} eventHandlers={{ remove: close }}>
      <div style={{ minWidth: 200 }}>
        <strong>Build FARP here</strong>
        <p>
          Helicopter pads:{" "}
          <select
            value={pads}
            onChange={(e) => setPads(Number(e.target.value))}
          >
            {PAD_OPTIONS.map((n) => (
              <option key={n} value={n}>
                {n}
              </option>
            ))}
          </select>
        </p>
        {quote === null && message === null && <p>Checking location...</p>}
        {quote !== null && (
          <p>
            Cost: {quote.cost}M (budget {quote.budget}M)
          </p>
        )}
        {quote?.error && <p style={{ color: "#b00020" }}>{quote.error}</p>}
        {message && <p style={{ color: "#b00020" }}>{message}</p>}
        <button
          onClick={buy}
          disabled={busy || quote === null || quote.error !== null}
        >
          Buy FARP
        </button>
        <p style={{ fontSize: "0.85em" }}>
          Then move helicopters in from Air Wing &gt; squadron &gt; Transfer.
        </p>
      </div>
    </Popup>
  );
}
