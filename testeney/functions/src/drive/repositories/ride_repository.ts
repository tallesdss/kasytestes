import {Timestamp} from "firebase-admin/firestore";
import {NewRideEntityData, RideAdapter, RideEntity} from "../entities/ride_entity";
import {distanceMeters, encodeGeohash, geohashNeighbors} from "../geohash";

// Same coarse cell size as DriverRepository's query precision — the two
// collections are queried from the same "3x3 neighbor grid" pattern.
const GEOHASH_QUERY_PRECISION = 5;

export class RideRepository {
  constructor(private db: FirebaseFirestore.Firestore) {}

  private collection() {
    return this.db.collection("rides");
  }

  async getFromId(rideId: string): Promise<RideEntity | null> {
    const snapshot = await this.collection().doc(rideId).get();
    if (!snapshot.exists) return null;
    return RideEntity.fromDocument(snapshot as FirebaseFirestore.QueryDocumentSnapshot);
  }

  async create(data: NewRideEntityData): Promise<RideEntity> {
    const ref = this.collection().doc();
    await ref.set(RideAdapter.toMap(data));
    return new RideEntity({...data, id: ref.id});
  }

  /**
   * Atomically assigns a driver to a ride — the compare-and-swap that
   * guarantees only ONE driver can win a given ride request. Two drivers
   * tapping "accept" at the same moment race the same Firestore transaction;
   * whichever commits first wins, the other reads a `status` that is no
   * longer "requested" and gets `false`. Same shape as
   * `UserRepository.claimWelcome`.
   */
  async acceptRide(rideId: string, driverId: string): Promise<boolean> {
    const ref = this.collection().doc(rideId);
    return this.db.runTransaction(async (tx) => {
      const snapshot = await tx.get(ref);
      if (!snapshot.exists) return false;
      if (snapshot.get("status") !== "requested") return false;
      tx.update(ref, {
        driverId,
        status: "accepted",
        acceptedAt: Timestamp.now(),
      });
      return true;
    });
  }

  /** Marks the ride as started (driver picked up the passenger). */
  async startRide(rideId: string): Promise<void> {
    await this.collection().doc(rideId).update({
      status: "in_progress",
      startedAt: Timestamp.now(),
    });
  }

  /** Marks the ride as completed (driver dropped off the passenger). */
  async completeRide(rideId: string): Promise<void> {
    await this.collection().doc(rideId).update({
      status: "completed",
      completedAt: Timestamp.now(),
    });
  }

  /**
   * Finds pending ride requests within `radiusMeters` of (lat, lng), for a
   * driver deciding what to accept. Rides aren't readable directly by
   * non-parties (see firestore.rules), so this is the only path a driver has
   * to discover a nearby request — same geohash neighbor-cell pre-filter as
   * `DriverRepository.findNearbyOnline`, then an exact haversine cut.
   */
  async findNearbyRequested(lat: number, lng: number, radiusMeters: number): Promise<RideEntity[]> {
    const cells = geohashNeighbors(encodeGeohash(lat, lng, GEOHASH_QUERY_PRECISION));

    const snapshots = await Promise.all(
      cells.map((cell) =>
        this.collection()
          .where("status", "==", "requested")
          .where("pickupGeohash", ">=", cell)
          .where("pickupGeohash", "<", cell + "~")
          .get()
      )
    );

    const byId = new Map<string, RideEntity>();
    for (const snapshot of snapshots) {
      for (const doc of snapshot.docs) {
        byId.set(doc.id, RideEntity.fromDocument(doc));
      }
    }

    return Array.from(byId.values()).filter(
      (ride) => distanceMeters(lat, lng, ride.pickupLat, ride.pickupLng) <= radiusMeters
    );
  }

  /** Cancels a ride — only valid before it reaches a terminal state. */
  async cancelRide(rideId: string, reason?: string): Promise<boolean> {
    const ref = this.collection().doc(rideId);
    return this.db.runTransaction(async (tx) => {
      const snapshot = await tx.get(ref);
      if (!snapshot.exists) return false;
      const status = snapshot.get("status");
      if (status === "completed" || status === "canceled") return false;
      tx.update(ref, {
        status: "canceled",
        canceledAt: Timestamp.now(),
        cancelReason: reason ?? null,
      });
      return true;
    });
  }
}
