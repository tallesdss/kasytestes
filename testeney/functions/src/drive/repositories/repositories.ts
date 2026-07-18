import * as admin from "firebase-admin";
import {DriverRepository} from "./driver_repository";
import {RideRepository} from "./ride_repository";

// Global variables reused across invocations — same convention as
// core/data/repositories/repositories.ts.
const firestore = admin.firestore();

export const driverRepository = new DriverRepository(firestore);
export const rideRepository = new RideRepository(firestore);
