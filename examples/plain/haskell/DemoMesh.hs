-- Each face of a polyhedron consumes one color per corner.
module DemoMesh (coloredMesh, MeshChunk (..), emptyChunk, mcCount, addChunk, finalizeChunk) where

import Data.Array (listArray, (!))
import MathDraw.Plain

type RGB = (Double, Double, Double)

coloredMesh :: [Pt3] -> [RGB] -> [[Int]] -> Draw Mesh3D
coloredMesh verts cols faces = do
  let colors = listArray (0, length cols - 1) cols
  mesh <- meshPolyhedron verts faces
  meshSetVertexColors [colors ! i | face <- faces, i <- face] mesh

data MeshChunk = MeshChunk ![[Pt3]] ![[RGB]] ![[[Int]]] !Int

emptyChunk :: MeshChunk
emptyChunk = MeshChunk [] [] [] 0

mcCount :: MeshChunk -> Int
mcCount (MeshChunk _ _ _ n) = n

addChunk :: [Pt3] -> [RGB] -> [[Int]] -> MeshChunk -> MeshChunk
addChunk vs cs fs (MeshChunk vss css fss n) =
  MeshChunk (vs : vss) (cs : css) (fs : fss) (n + length vs)

finalizeChunk :: MeshChunk -> Draw Mesh3D
finalizeChunk (MeshChunk vss css fss _) =
  coloredMesh (concat (reverse vss)) (concat (reverse css)) (concat (reverse fss))
