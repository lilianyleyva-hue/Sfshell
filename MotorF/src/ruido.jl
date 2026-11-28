# ruido.jl — Motor de física F (8/12)
# Ruido de Perlin 2D/3D, fBm, ruido "ridged" (crestas de montaña) y domain warping.

using Random

struct Perlin
    perm::Vector{Int}   # 512 valores 0..255
end

function Perlin(seed::Integer)
    rng = MersenneTwister(seed)
    p = randperm(rng, 256) .- 1
    return Perlin(vcat(p, p))
end

@inline fade(t::Float64) = t * t * t * (t * (t * 6 - 15) + 10)

@inline function grad2(h::Int, x::Float64, y::Float64)
    h &= 7
    h == 0 && return x + y
    h == 1 && return -x + y
    h == 2 && return x - y
    h == 3 && return -x - y
    h == 4 && return x
    h == 5 && return -x
    h == 6 && return y
    return -y
end

@inline function grad3(h::Int, x::Float64, y::Float64, z::Float64)
    h &= 15
    u = h < 8 ? x : y
    v = h < 4 ? y : ((h == 12 || h == 14) ? x : z)
    return ((h & 1) == 0 ? u : -u) + ((h & 2) == 0 ? v : -v)
end

"Perlin 2D en [-1, 1] aprox."
function noise2(P::Perlin, x::Float64, y::Float64)
    xi = floor(Int, x); yi = floor(Int, y)
    xf = x - xi; yf = y - yi
    X = xi & 255; Y = yi & 255
    p = P.perm
    aa = p[p[X + 1] + Y + 1]; ab = p[p[X + 1] + Y + 2]
    ba = p[p[X + 2] + Y + 1]; bb = p[p[X + 2] + Y + 2]
    u = fade(xf); v = fade(yf)
    x1 = lerp(grad2(aa, xf, yf), grad2(ba, xf - 1, yf), u)
    x2 = lerp(grad2(ab, xf, yf - 1), grad2(bb, xf - 1, yf - 1), u)
    return lerp(x1, x2, v) * 0.7071
end

"Perlin 3D en [-1, 1] aprox."
function noise3(P::Perlin, x::Float64, y::Float64, z::Float64)
    xi = floor(Int, x); yi = floor(Int, y); zi = floor(Int, z)
    xf = x - xi; yf = y - yi; zf = z - zi
    X = xi & 255; Y = yi & 255; Z = zi & 255
    p = P.perm
    A = p[X + 1] + Y; AA = p[A + 1] + Z; AB = p[A + 2] + Z
    B = p[X + 2] + Y; BA = p[B + 1] + Z; BB = p[B + 2] + Z
    u = fade(xf); v = fade(yf); w = fade(zf)
    return lerp(lerp(lerp(grad3(p[AA + 1], xf, yf, zf), grad3(p[BA + 1], xf - 1, yf, zf), u),
                     lerp(grad3(p[AB + 1], xf, yf - 1, zf), grad3(p[BB + 1], xf - 1, yf - 1, zf), u), v),
                lerp(lerp(grad3(p[AA + 2], xf, yf, zf - 1), grad3(p[BA + 2], xf - 1, yf, zf - 1), u),
                     lerp(grad3(p[AB + 2], xf, yf - 1, zf - 1), grad3(p[BB + 2], xf - 1, yf - 1, zf - 1), u), v), w)
end

"Ruido fractal (fBm) 2D."
function fbm2(P::Perlin, x::Float64, y::Float64, oct::Int; lac::Float64 = 2.0, gain::Float64 = 0.5)
    s = 0.0; a = 1.0; f = 1.0; norm = 0.0
    for _ in 1:oct
        s += a * noise2(P, x * f, y * f)
        norm += a
        a *= gain; f *= lac
    end
    return s / norm
end

function fbm3(P::Perlin, x::Float64, y::Float64, z::Float64, oct::Int)
    s = 0.0; a = 1.0; f = 1.0; norm = 0.0
    for _ in 1:oct
        s += a * noise3(P, x * f, y * f, z * f)
        norm += a
        a *= 0.5; f *= 2.0
    end
    return s / norm
end

"Ruido de crestas (montañas afiladas) en [0, 1]."
function ridged2(P::Perlin, x::Float64, y::Float64, oct::Int)
    s = 0.0; a = 0.5; f = 1.0; w = 1.0; norm = 0.0
    for _ in 1:oct
        r = 1 - abs(noise2(P, x * f, y * f))
        r = r * r * w
        w = clamp(r * 2, 0.0, 1.0)   # las crestas altas tienen más detalle
        s += r * a
        norm += a
        a *= 0.5; f *= 2.1
    end
    return s / norm
end
