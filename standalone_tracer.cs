using System;

public sealed class AutoLensStandaloneField
{
    public int[] attempted, passed;
    public double rms, centroidX, centroidY;
    public double variance0, varianceLinear, varianceQuadratic;
}

// Sequential, centered spherical surfaces. All positions and signed radii
// are in mm. The object medium is air and the first vertex is at z = 0.
public static class AutoLensStandaloneTracer
{
    private const double Roundoff = 32 * 2.2204460492503131e-16;

    private static bool Finite(double value)
    {
        return !double.IsNaN(value) && !double.IsInfinity(value);
    }

    private static bool ValidPrescription(double[] radii, double[] thickness, double[] indicesAfter)
    {
        if (radii == null || thickness == null || indicesAfter == null || radii.Length == 0 ||
            radii.Length != thickness.Length || radii.Length != indicesAfter.Length)
            return false;

        for (int i = 0; i < radii.Length; i++)
        {
            if (!Finite(radii[i]) || !Finite(thickness[i]) || thickness[i] < 0 ||
                !Finite(indicesAfter[i]) || indicesAfter[i] <= 0)
                return false;
        }
        return true;
    }

    private static bool ValidApertures(double[] apertures, int count)
    {
        if (apertures == null || apertures.Length != count) return false;
        // Positive infinity means no mechanical boundary was specified.
        foreach (double aperture in apertures)
            if (!(aperture > 0)) return false;
        return true;
    }

    // The incoming line passes through (pupilX, pupilY, pupilZ); its
    // reference plane can lie behind the first surface (a virtual pupil).
    // Returns the actual image-plane intersection, or null if the ray fails.
    public static double[] Trace(double[] radii, double[] thickness, double[] indicesAfter,
                                 double[] semiDiameters, double fieldDeg,
                                 double pupilX, double pupilY, double pupilZ)
    {
        if (!ValidPrescription(radii, thickness, indicesAfter) ||
            !ValidApertures(semiDiameters, radii.Length) ||
            !Finite(fieldDeg) || Math.Abs(fieldDeg) >= 90 ||
            !Finite(pupilX) || !Finite(pupilY) || !Finite(pupilZ))
            return null;

        double angle = fieldDeg * (Math.PI / 180);
        double ix, iy, slopeX, slopeY;
        if (!TraceCore(radii, thickness, indicesAfter, semiDiameters, Math.Sin(angle), Math.Cos(angle),
                       pupilX, pupilY, pupilZ, out ix, out iy, out slopeX, out slopeY)) return null;
        return new double[] { ix, iy };
    }

    private static bool TraceCore(double[] radii, double[] thickness, double[] indicesAfter,
                                  double[] semiDiameters, double dy, double dz, double pupilX,
                                  double pupilY, double pupilZ, out double imageX, out double imageY,
                                  out double slopeX, out double slopeY)
    {
        imageX = imageY = slopeX = slopeY = 0;
        double dx = 0;
        double x = pupilX, y = pupilY, z = pupilZ;
        double indexBefore = 1;

        for (int i = 0; i < radii.Length; i++)
        {
            double aperture = semiDiameters[i];

            // Work in this vertex's frame. First project the line onto the
            // tangent plane, then solve the small correction to reach the sag.
            double toVertex = -z / dz;
            double planeX = x + toVertex * dx;
            double planeY = y + toVertex * dy;
            double sagDistance = 0;
            double nx = 0, ny = 0, nz = -1;
            if (radii[i] != 0)
            {
                double k = 1 / radii[i];
                double a = dz - k * (planeX * dx + planeY * dy);
                double kx = k * planeX, ky = k * planeY;
                double transverse = kx * kx + ky * ky;
                double discriminant = a * a - transverse;
                if (!Finite(discriminant) || discriminant < 0) return false;

                // k*s^2 - 2*a*s + k*(planeX^2+planeY^2) = 0.
                // Select the root entering from the object side. Rationalize
                // it for a positive a so shallow surfaces retain their sag.
                double root = Math.Sqrt(discriminant);
                if (a > 0)
                    sagDistance = (kx * planeX + ky * planeY) / (a + root);
                else
                    sagDistance = (a - root) / k;
                z = sagDistance * dz;
                nx = k * (planeX + sagDistance * dx);
                ny = k * (planeY + sagDistance * dy);
                nz = k * z - 1;
                if (nz > 0) return false; // opposite hemisphere, not the optical surface
            }
            else
            {
                z = 0;
            }
            if (i > 0 && toVertex + sagDistance < -Roundoff * (1 + Math.Abs(toVertex) + Math.Abs(sagDistance)))
                return false;

            x = planeX + sagDistance * dx;
            y = planeY + sagDistance * dy;
            double ax = x / aperture, ay = y / aperture;
            if (!Finite(x) || !Finite(y) || ax * ax + ay * ay > 1 + Roundoff) return false;

            double normalLength = Math.Sqrt(nx * nx + ny * ny + nz * nz);
            if (!Finite(normalLength) || normalLength == 0) return false;
            nx /= normalLength;
            ny /= normalLength;
            nz /= normalLength;
            double cosI = -(nx * dx + ny * dy + nz * dz);
            if (cosI <= 0) return false;

            double indexAfter = indicesAfter[i];
            if (indexBefore != indexAfter)
            {
                double eta = indexBefore / indexAfter;
                // |d x n| remains accurate even at near-normal incidence.
                double cx = dy * nz - dz * ny, cy = dz * nx - dx * nz, cz = dx * ny - dy * nx;
                double sinT2 = eta * eta * (cx * cx + cy * cy + cz * cz);
                if (!Finite(sinT2) || sinT2 > 1 + Roundoff) return false;
                double cosT = Math.Sqrt(Math.Max(0, 1 - sinT2));
                double normalTerm = (eta - 1) * (eta + 1) / (eta * cosI + cosT);
                dx = eta * dx + normalTerm * nx;
                dy = eta * dy + normalTerm * ny;
                dz = eta * dz + normalTerm * nz;
                double length = Math.Sqrt(dx * dx + dy * dy + dz * dz);
                if (!Finite(length) || length == 0 || dz <= 0) return false;
                dx /= length;
                dy /= length;
                dz /= length;
            }
            indexBefore = indexAfter;
            // Last thickness is the distance from the last vertex to the
            // fixed plane image; other thicknesses lead to the next vertex.
            z -= thickness[i];
        }

        double toImage = -z / dz;
        if (!Finite(toImage) || toImage < -Roundoff * (1 + Math.Abs(z))) return false;
        imageX = x + toImage * dx;
        imageY = y + toImage * dy;
        slopeX = dx / dz;
        slopeY = dy / dz;
        return Finite(imageX) && Finite(imageY) && Finite(slopeX) && Finite(slopeY);
    }

    // Two paraxial basis rays give y_stop = A * y_first + B * tan(field).
    // The stop height is evaluated before refraction at the stop itself.
    private static double PupilCenter(double[] radii, double[] thickness, double[] indices,
                                      int stopIndex, double fieldTangent)
    {
        if (stopIndex <= 0 || fieldTangent == 0) return 0;
        double a = 1, b = 0, c = 0, d = 1, indexBefore = 1;
        for (int i = 0; i < stopIndex; i++)
        {
            double indexAfter = indices[i];
            if (radii[i] != 0)
            {
                double power = (indexAfter - indexBefore) / radii[i];
                c -= power * a;
                d -= power * b;
            }
            double translation = thickness[i] / indexAfter;
            a += translation * c;
            b += translation * d;
            indexBefore = indexAfter;
        }
        return -(b / a) * fieldTangent;
    }

    public static AutoLensStandaloneField MeasureField(double[] radii, double[] thickness,
        double[][] indicesByWave, double[] semiDiameters, int stopIndex, double epd, double fieldDeg,
        double[] spectralWeights, int rings, int angles)
    {
        if (radii == null || !ValidApertures(semiDiameters, radii.Length) ||
            stopIndex < -1 || stopIndex >= radii.Length || !Finite(epd) || epd <= 0 ||
            !Finite(fieldDeg) || Math.Abs(fieldDeg) >= 90 || indicesByWave == null ||
            indicesByWave.Length == 0 || spectralWeights == null || indicesByWave.Length != spectralWeights.Length ||
            rings <= 0 || angles <= 0 || rings > int.MaxValue / angles) return null;
        double maxWeight = 0;
        for (int w = 0; w < indicesByWave.Length; w++)
        {
            if (!ValidPrescription(radii, thickness, indicesByWave[w]) ||
                !Finite(spectralWeights[w]) || spectralWeights[w] < 0) return null;
            maxWeight = Math.Max(maxWeight, spectralWeights[w]);
        }
        if (maxWeight == 0) return null;

        var result = new AutoLensStandaloneField {
            attempted = new int[indicesByWave.Length], passed = new int[indicesByWave.Length]
        };
        double angle = fieldDeg * (Math.PI / 180);
        double dy = Math.Sin(angle), dz = Math.Cos(angle);
        double totalWeight = 0, meanSlopeX = 0, meanSlopeY = 0;
        double positionMoment = 0, mixedMoment = 0, slopeMoment = 0;
        for (int w = 0; w < indicesByWave.Length; w++)
        {
            double[] indices = indicesByWave[w];
            double center = PupilCenter(radii, thickness, indices, stopIndex, dy / dz);
            if (!Finite(center)) return null;
            double weight = spectralWeights[w] / maxWeight;
            result.attempted[w] = rings * angles;
            for (int ring = 0; ring < rings; ring++)
            {
                double radius = (epd / 2) * Math.Sqrt((ring + 0.5) / rings);
                for (int az = 0; az < angles; az++)
                {
                    double phi = (2 * Math.PI / angles) * (az + (ring % 2) * 0.5);
                    double px = radius * Math.Cos(phi), py = center + radius * Math.Sin(phi);
                    double x, y, sx, sy;
                    if (!TraceCore(radii, thickness, indices, semiDiameters, dy, dz, px, py, 0,
                                   out x, out y, out sx, out sy)) continue;
                    result.passed[w]++;
                    if (weight == 0) continue;

                    // Weighted online central moments for position, exit slope,
                    // and their covariance. Translating the plane adds delta*slope
                    // to each ray and moves the centroid by its weighted mean.
                    double newWeight = totalWeight + weight;
                    double fraction = weight / newWeight;
                    double factor = weight * (totalWeight / newWeight);
                    double rx = x - result.centroidX, ry = y - result.centroidY;
                    double ux = sx - meanSlopeX, uy = sy - meanSlopeY;
                    positionMoment += factor * (rx * rx + ry * ry);
                    mixedMoment += factor * (rx * ux + ry * uy);
                    slopeMoment += factor * (ux * ux + uy * uy);
                    result.centroidX += fraction * rx;
                    result.centroidY += fraction * ry;
                    meanSlopeX += fraction * ux;
                    meanSlopeY += fraction * uy;
                    totalWeight = newWeight;
                }
            }
            if (result.passed[w] == 0) return null;
        }
        result.variance0 = positionMoment / totalWeight;
        result.varianceLinear = 2 * mixedMoment / totalWeight;
        result.varianceQuadratic = slopeMoment / totalWeight;
        result.rms = Math.Sqrt(result.variance0);
        return Finite(result.rms) && Finite(result.varianceLinear) && Finite(result.varianceQuadratic) ? result : null;
    }

    // Propagate a unit-height collimated marginal ray in (height, n*angle).
    // Its final values are the A and C entries of the system matrix. Return
    // image-space EFL and BFL from the last vertex, excluding image distance.
    public static double[] Paraxial(double[] radii, double[] thickness, double[] indicesAfter)
    {
        if (!ValidPrescription(radii, thickness, indicesAfter)) return null;
        double height = 1, reducedAngle = 0, indexBefore = 1;
        for (int i = 0; i < radii.Length; i++)
        {
            double indexAfter = indicesAfter[i];
            if (radii[i] != 0)
                reducedAngle -= height * ((indexAfter - indexBefore) / radii[i]);
            if (i < radii.Length - 1)
                height += thickness[i] * (reducedAngle / indexAfter);
            indexBefore = indexAfter;
        }
        if (!Finite(reducedAngle) || reducedAngle == 0 || !Finite(height)) return null;
        double efl = -indexBefore / reducedAngle;
        double bfl = height * efl;
        return Finite(efl) && Finite(bfl) ? new double[] { efl, bfl } : null;
    }
}
